# 阶段 C：移动检查、借用检查、drop 展开

docs/ownership.md 的阶段 C。目标：所有权语义的程序（`NAVI_STD=lib/std2`）在 MIR 上做和 rustc 一样的检查——值被 move 之后不能再用、借用不能冲突、引用不能活得比它指向的值长——并把 drop 放到 MIR 里。代码生成（不靠 GC、drop 真正执行、panic 展开）是阶段 D 的事：阶段 C 结束时所有权语义的程序能被完整检查，`navi build` 在检查通过后报"代码生成在阶段 D"。

做法照 rustc（MIR borrowck、NLL）。旧语义的程序完全不受影响：下面的改动都只在 `Crate.ownership` 时生效。

## 1. MIR 的改动

现在的 MIR 是给 GC 语言的：操作数只有 `Copy`，没有 drop、没有存储期结束、没有展开边。所有权语义的 MIR 要补上 rustc MIR 里的这些：

- **`Operand::Move(place)`**：按值使用一个非 `Copy` 的 place（`Copy` 类型仍是 `Operand::Copy`）。是否 `Copy` 由类型检查的结果决定（求解 `T: Copy`）。
- **`Term::Drop { place, target, unwind }`**：在作用域结束、被覆盖赋值之前 drop 一个可能持有值的 place。`Term::Call` 和 `Term::Drop` 加 `unwind: Option<usize>`（展开时去的清理块）；清理块只做 drop，阶段 D 生成代码。
- **`Stmt::StorageDead(local)`**：局部变量和临时值的存储期结束（作用域末尾、语句末尾的临时值），借用检查据此报"活得不够长"。
- **借用的种类**：`Rvalue::Ref` 的 `is_mut` 换成 `BorrowKind`：共享、可变、两段式可变（`v.push(v.len())` 这种自动取引用的方法调用，rustc 的 two-phase borrow）、浅借用（match 守卫里对被匹配值的保护，rustc 的 fake borrow）。
- **临时值的生命期**按 Rust 2024：语句末尾 drop；`let x = &temp()` 延长到 `x` 的作用域；`if let`/`match` 的被匹配值里的临时值在分支结束时 drop（2024 的 `if let` 规则）。
- **`defer`** 在新语义里不存在（spec：资源在 `Drop` 里释放），所以 `PushDefer`/`PopDefer` 不会出现。

MIR 的构建（mir/build、expr、pat）按这些规则在所有权语义下生成；之后的各个优化和 GC 相关的 pass（escape、boxing、sroa……）不对所有权语义的函数运行（阶段 D 重新决定哪些保留）。

## 2. 类型里的区域：从擦除的类型重新编号

MIR 的类型是去掉区域的（阶段 B3）。借用检查像 rustc 一样**重新编号**：每个局部变量的类型里每个能放区域的位置（引用、结构体的区域实参、`dyn` 的对象生命周期）各给一个新的区域变量。别的区域来自：

- **签名**：函数自己的签名（`FnSig.rsig`）里的区域是**全称区域**（参数、`'static`、省略生成的 `'1`……）；调用别的函数时把它的 `rsig` 里的区域参数换成新的区域变量，参数和实参、返回值和目标之间按子类型关系生成约束。
- **字段、impl 头、关联类型**：用 B3 的带区域版本（`Field.rty`、`ImplInfo.rself_ty` 等）做投影和方法调用。
- **用户写的标注**：`let x: &'static str = ...`、`as` 和 turbofish 里写的区域。类型检查目前不保留函数体里的区域，要加：函数体里的标注带区域地 lower 一次（没写的是新的区域变量），记在 `BodyInfo` 里。
- **型变（variance）**：子类型关系要知道每个泛型参数是协变、逆变还是不变（`&'a mut T` 对 `T` 不变，`Cell<T>` 不变）。按 rustc 的做法从字段推出每个结构体和枚举的参数的型变（不动点），B 阶段没有做，这里补上。
- **隐含约束**：函数参数的类型良构带来的约束（参数是 `&'a T` 就有 `T: 'a`），和 `Generics.outlives`（`'a: 'b`、`T: 'a`）一起是全称区域之间已知成立的关系。

## 3. 移动检查

照 rustc 的 MoveData：每个局部变量和它被 move 过的字段路径组成一棵树（`a`、`a.b`、`a.b.c`），在 MIR 上做"可能未初始化"的数据流。报：

- 使用已 move 的值（"use of moved value: `x`"，附 move 发生的位置和"move 因为类型没有实现 Copy"），包括部分 move 后使用整体；
- 使用可能未初始化的变量；给没有 `mut` 的变量赋第二次值；
- 从借用里 move 出去（`*r`、`v[i]`、`&self` 的字段）；从 `Fn`/`FnMut` 闭包捕获的变量里 move 出去；
- 对实现了 `Drop` 的类型做部分 move（rustc E0509）。

## 4. 借用检查（NLL）

照 rustc 的 NLL：

1. **区域推断**：对 MIR 做一遍"带区域的类型检查"，得到区域之间的 outlives 约束（赋值的子类型关系、调用、重借用 `&mut *r` 要求新借用的区域被 `r` 的区域包含、投影和方法调用）。再加上**活跃性约束**：一个区域变量在它所在的变量活着的每个点都包含这个点。区域的值是 MIR 上点的集合加上全称区域，按约束图的强连通分量传播求出。
2. **全称区域的检查**：推出来要求 `'a: 'b`、但签名没写也推不出来的，报"lifetime may not live long enough"（附哪个参数、哪个返回值）。
3. **借用冲突**：每个借用（`Ref`）在它的区域包含的点上有效。对每个访问（读、写、move、存储期结束、drop）检查和这时有效的借用是否冲突：共享借用期间不能写和 move，可变借用期间不能读写；两段式借用到真正使用时才激活。报 rustc 的那一组："cannot borrow `x` as mutable because it is also borrowed as immutable"、"cannot assign to `x` because it is borrowed"、"cannot move out of `x` because it is borrowed"、"`x` does not live long enough"、"cannot return reference to local variable"，都附借用发生和后来使用的位置。
4. **drop 检查（dropck）**：drop 一个实现了 `Drop` 的值时，它里面的区域必须还活着（没有 `#[may_dangle]`：比 rustc 保守，`Vec<&T>` 这种 std 的容器在阶段 E 用 std 内部的标注放宽）。

## 5. 闭包

- **捕获**（spec：Rust 2021）：按闭包体里怎么用每个路径决定捕获方式——只读的共享借用、修改的可变借用、move 走的按值；捕获的是用到的路径（`a.b`），不是整个变量；`move` 一律按值。B4 已经据此判断 `Fn`/`FnMut`/`FnOnce`，这里把捕获列表正式算出来，闭包的环境就是这些捕获。
- **检查**：闭包体单独检查，被捕获的引用的区域对它是外部给的；闭包体需要的这些区域之间的关系（rustc 的 closure region requirements）传回创建它的函数，在那里检查。

## 6. drop 展开

- 每个可能持有值、类型需要 drop（自己实现了 `Drop`，或字段需要）的 place，在作用域结束、被覆盖、展开时 drop。
- 只在一些路径上被 move 过的变量，用 **drop 标志**（一个局部的 bool）记它是否还持有值；完全 move 走的不 drop，部分 move 的只 drop 剩下的字段。
- `Term::Drop` 在阶段 D 变成对类型的 drop 函数（先调用 `Drop::drop`，再逐个 drop 字段）的调用。

## 7. 诊断

rustc 的借用错误有好几个位置（借用在这里、在这里又用了）。`diag::Error` 加 `notes: Vec<(位置, 文字)>`，打印成错误下面缩进的 `note:` 行，语言服务器作为 `relatedInformation` 发出。测试的 `//~ ERROR` 只比对主消息；notes 用 `//~ NOTE` 标注（同 rustc 的 ui 测试）。

## 8. 步骤

| 步骤 | 内容 | 测试 |
|---|---|---|
| C1 | 诊断的 notes；MIR：`Move`、`Drop` 和 unwind 边、`StorageDead`、借用种类、临时值的生命期（2024）；所有权语义的 MIR 构建；`navi build`/`mir-dump` 对所有权语义的程序只检查 | tests/own/mir：MIR 的 dump 对比（move、drop、存储期的位置） |
| C2 | 移动检查 | tests/own/borrowck/{ok,err}：move 相关的对错例子 |
| C3 | 型变推导；用户标注带区域；重新编号；带区域的 MIR 类型检查；NLL 区域推断；全称区域检查 | 生命周期相关的对错例子（返回局部引用、`'a`/`'b` 不够长……） |
| C4 | 借用冲突检查（含两段式借用、浅借用）；dropck | 借用冲突的对错例子 |
| C5 | 闭包捕获（2021 按路径）、闭包的区域要求 | 闭包相关的对错例子 |
| C6 | drop 展开（drop 标志、部分 move） | MIR dump 对比 |

进度：

- C1 已完成（2026-12-08）。`diag::Error.notes`（打印成下面缩进的 `note:` 行；语言服务器的 relatedInformation 等 C2 有了带 notes 的错误时接上）。MIR：`Operand::Move`、`Term::Drop`（`unwind` 先都是 None，C6 加清理块）、`Stmt::StorageDead`、`Rvalue::Ref` 的 `kind`（`BK_PLAIN`/`BK_TWO_PHASE`/`BK_FAKE`）。构建器的 drop 作用域（`Builder.drops`：函数、块、每条语句、if 的条件和 then、match 的每个分支、每轮循环），break/continue/return 和条件、模式失败的路径都离开经过的作用域；赋值先 drop 旧值；`let x = &temp()` 的临时值活到块结束；`&mut` 接收者是两段式借用。是否 move 看 `Info::is_copy`，是否放 drop 看 `Info::needs_drop`（drop 展开在 C6 按 move 再定）。`mir/own.navi`：前端里对所有权语义的程序构建并检查 MIR（`check_specs` 里，`navi mir-dump` 显示），要生成代码的入口报"代码生成在阶段 D"。tests/own/mir/scopes.navi 对比 MIR。
- 留给 C2：带守卫的 match 分支现在在守卫之前就把值 move 进绑定，要照 rustc 在守卫里按引用绑定、守卫通过后再 move。match 守卫的浅借用（`BK_FAKE`）在 C4 加。
- C2 已完成（2026-12-08）。`mir/movecheck.navi`：每个局部变量经字段到达的 move 路径，前向数据流（可能未初始化、因 move 而未初始化、可能已初始化），报 use/borrow of (partially) moved value（note 给出 move 的位置和类型；循环里是"上一轮"）、未初始化和可能未初始化、从 `&`/`&mut`/原始指针和下标里 move 出、从实现了 `Drop` 的类型里 move 出字段、不可变绑定赋值两次（note 给出第一次）、部分赋值从未初始化的绑定、给不可变绑定的字段赋值。所有权语义下类型检查不再报"给不可变局部变量赋值"（`let x; x = 1;` 合法），交给这里，同 rustc。守卫执行时绑定就是被匹配的位置（`Builder.guard_alias`），守卫通过后再绑定。MIR 的语句和终结符记下源码位置（`Func.stmt_pos`、`term_pos`）。派生在所有权语义下按引用拆开（`TypeInfo::set_by_ref`，`match self`），`Clone` 直接克隆引用；程序的语义在加载 crate 时就定下（派生要用）。闭包体和构建器分段填写的临时值先不查（C5 重做闭包的环境）。tests/own/borrowck/{ok,err}/moves.navi；测试里写了 `//~ NOTE` 的文件也比对 notes。
- C3 已完成（2026-12-08）。`types/variance.navi`：从字段（带区域的 `Field.rty`）推出结构体和枚举每个参数的型变，不动点；`PhantomData<T>` 协变。`mir/nll.navi`：区域变量（0 是 `'static`，接着是函数及其 impl/trait 的生命周期参数，即全称区域；`K_REGION` 的 `R_VAR`），参数和结果的类型用 `rsig`（全称区域），其余局部变量重新编号；带区域的 MIR 类型检查（赋值、借用、构造、`Unsize`、`MakeDyn`、调用实例化 `rsig`），按型变生成 outlives 约束，重借用被它经过的引用（到第一个共享引用为止）包含；局部变量的活跃性（后向数据流）让它类型里的区域含它活着的点；约束传播到不动点；全称区域只能含已知它包含的全称区域的终点（`'static`、自身、`Generics.outlives`、参数类型隐含的 `&'a T` 中 `T: 'a`，传递闭包），否则报 "lifetime may not live long enough: 'b must outlive 'a (add the bound 'b: 'a)"，位置是约束图里从 `'b` 到 `'a` 的路径上最后一条有位置的约束。借用（`Borrow`：区域、place、种类、位置）留给 C4。函数体里用户写的生命周期标注还没有带进来（`let x: &'static T` 现在按推断变量处理），C4 的测试需要时补。tests/own/borrowck/{ok,err}/lifetimes.navi。
- C4 已完成（2026-12-08）。`mir/borrowck.navi`：借用从取得处起有效，在它的区域不含的点失效（之后不再恢复，同 rustc），被借的 place 所在局部变量整个被覆盖或存储期结束时也失效；每次访问（读、写、move、共享/可变借用、`StorageDead`、`drop`）和当时有效、位置重叠（同一局部变量，不同字段和变体不相交）的借用比较；写整个局部变量和结束存储期是"浅"的，经解引用的借用不受影响。两段式借用到它的引用被使用时才算可变借用。报 rustc 的那一组（cannot borrow as mutable because also borrowed as immutable、more than once at a time、immutable because also mutable、cannot use because mutably borrowed、cannot move out because borrowed、cannot assign because borrowed、does not live long enough、cannot return reference to local variable），note 给出借用处和后来使用处（借用的区域流入的变量所在局部变量此后第一次被读或经它写）。drop 检查：区域推断把可能有值的 `drop` 当作使用（movecheck 给出哪些 `drop` 作用在已经 move 走的值上），所以被 drop 的值类型里的区域在 drop 处必须还活着（没有 `#[may_dangle]`）。块结束处的 drop 和存储期结束记在 `}` 的位置。还没做：match 守卫的浅借用（`BK_FAKE`：守卫里改被匹配的值不报），函数体里用户写的生命周期标注。tests/own/borrowck/{ok,err}/conflicts.navi。
- C5 已完成（2026-12-08）。`mir/ownclosure.navi`：闭包按 Rust 2021 逐个路径（局部变量经结构体和元组字段，不经解引用）捕获：只读的按共享引用、修改的按可变引用、按值用掉的（非 `Copy`）按值，`move` 闭包都按值，被 match 拆开的在 `FnOnce` 闭包里按值；父子路径合并成父路径、取较强的方式；里面的闭包捕获的外层路径按它的方式算。环境是捕获组成的元组，闭包值就是这个元组（`Aggregate`），`Fn` 的函数体拿 `&环境`、`FnMut` 拿 `&mut 环境`、`FnOnce` 按值拿；函数体里用到被捕获的路径时改写成环境的字段（`Builder.cap_paths`、`capture_place`）。区域推断把闭包值看成它的环境元组，所以闭包借的东西在闭包活着时一直被借；闭包是否需要 drop 看环境。调用 `Fn` 闭包是读、`FnMut` 闭包是可变借用、`FnOnce` 闭包是 move。闭包体也做移动检查和借用检查。还没做：闭包体对被捕获引用的区域之间的要求不传回创建它的函数（rustc 的 closure region requirements），闭包体里这些区域按推断变量处理（少数写法会漏报）；rustc 的"独占的不可变借用"（经 `&mut` 解引用修改）按可变借用处理。tests/own/borrowck/{ok,err}/closures.navi。
- C6 已完成（2026-12-08）。`movecheck::elaborate`（借用检查之后）：用移动检查的数据流，每个 `drop` 处：所有路径上都已 move 走的去掉；都在的保留；结构体或元组有字段被 move 走的逐个字段展开（只 drop 剩下的）；取决于走哪条路的用 drop 标志（一个 bool 局部变量：入口为 false，参数为 true，初始化时设 true，move 和存储期开始、结束时设 false，调用的目标在调用之后的块里设），`drop` 前先判断。部分被 move 的枚举用被 move 的那部分的标志判断整个值。还没做：展开（unwind）时的清理块：`Term::Call` 还没有 unwind 边，`Term::Drop` 的 `unwind` 都是 None，跟阶段 D 的 panic 展开一起做。tests/own/mir/scopes.navi 的对比里有 drop 展开的结果。

对错例子参照 rustc 的 tests/ui/borrowck、tests/ui/nll 里常见的（每类挑有代表性的，改写成 navi 的写法），每一步结束时 verify 和 stress 都要过（旧语义不受影响）。

## 9. 不做的

- Polonius（rustc 也还没默认开）；NLL 拒绝而 Polonius 接受的那几种写法照样报错（同 rustc 现状）。
- `#[may_dangle]` 给用户用：只给 std 内部（阶段 E）。
- async 的借用检查（跨 `.await` 的借用）跟阶段 F 的协程变换一起做。
