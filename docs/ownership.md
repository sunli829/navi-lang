# 所有权、无 GC、无运行时、Future 异步（设计草案，2026-12-07）

目标：navi 的内存和并发模型改成和 Rust 一样。

- **所有权**：move、`Copy`、`Drop`、借用检查、生命周期。
- **没有 GC**：内存由所有权管理，`Box`/`Rc`/`Arc`/`Cell`/`RefCell` 回到 std。
- **没有运行时**：没有调度器、没有绿色线程、没有 netpoller；`thread::spawn` 是 OS 线程。
- **异步**：`async fn`/`async {}`/`.await`，`Future` 由编译器变换成状态机，`Pin`、`Waker`、`Context` 同 Rust。

保留：语法和工具链（模板字符串、派生宏和属性宏、模块和包、fmt/lsp/doc、自己的后端和链接器、编译速度的设计）。

## 1. 语言（spec 要改的地方）

| 方面 | 现在 | 改成（同 Rust） |
|---|---|---|
| 赋值、传参 | 浅拷贝 | 非 `Copy` 的类型 move，之后不能再用；`Copy` trait（可 derive） |
| `&T`/`&mut T` | GC 指针，可随意存放 | 借用：`&mut` 独占、`&` 共享，带生命周期；不能比被借用的值活得长 |
| 生命周期 | 无 | `'a` 参数、省略规则、`'static`、`T: 'a`、`for<'a>`（`Fn(&T)` 需要）、方差 |
| 堆 | `&T{}` 分配在 GC 堆 | `Box::new`；共享用 `Rc`/`Arc`，内部可变用 `Cell`/`RefCell`/`Mutex<T>` |
| 资源释放 | `defer`、`close()` | `Drop`（离开作用域时自动调用）；去掉 `defer`、`close()` |
| 集合 | 引用语义（拷贝共享） | 值语义（move；`clone()` 深拷贝） |
| 闭包 | 按引用捕获 | 同 Rust：按需借用或 `move` 捕获；`Fn`/`FnMut`/`FnOnce` |
| 并发 | 绿色线程、`select`、channel 关闭 | OS 线程；`Send`/`Sync`（auto trait）；`mpsc` channel（发送端全部 drop 时关闭）；去掉 `select` 关键字 |
| 锁 | `lock()`/`unlock()` | `Mutex<T>` 返回 guard，guard 被 drop 时解锁 |
| 异步 | 无（用绿色线程） | `async`/`.await`、`Future`、`Pin`、`Unpin` |
| panic | 展开、执行 `defer` | 同 Rust：默认展开，展开时调用 `Drop`，`catch_unwind` 能接住；`panic = "abort"` 可选 |
| unsafe | 少量 | 同 Rust：原始指针、`unsafe impl Send/Sync`、`MaybeUninit`、`ManuallyDrop` |

## 2. 编译器

现有能沿用的：词法和语法分析、名字解析、trait 求解、MIR、单态化（已经是 Rust 式的单态化）、SSA 后端、目标文件和链接器、wasm 后端、增量缓存和构建图。

要做的：

1. **语法**：生命周期参数和标注、`move` 闭包、`async`/`.await`、`dyn Trait + 'a`、`impl Trait + 'a`、`for<'a>`。
2. **类型**：类型里带区域（`&'a T`）；泛型的生命周期参数；方差推导；`T: 'a` 和隐含约束；省略规则；auto trait（`Send`/`Sync`/`Unpin`，按结构推导，可 `unsafe impl`/负 impl）；`Copy`、`Drop`、`Sized`/`?Sized`。
3. **MIR 检查**：
   - 移动检查：用了已经 move 走的值；部分 move；
   - 借用检查：NLL（按活性推导区域，同 Rust 2018 起的做法），两阶段借用；以后可换 Polonius；
   - drop 展开：在作用域出口和 move 之后插入 drop，必要时用 drop 标志。
4. **async**：MIR 上的协程变换。跨 `.await` 活着的局部变量放进状态机结构体，生成 `Future::poll`；`Pin` 保证地址不变。
5. **代码生成**：
   - 去掉 GC 相关的全部：写屏障、栈映射、安全点和轮询、栈对象、栈移动、精确停顿；
   - 分配走全局分配器（默认 malloc，可用 `#[global_allocator]` 换）；
   - 去掉逃逸分析（堆和栈由程序员用 `Box` 显式决定）；
   - panic 展开（同 Rust，见第 5 节）：landing pad 加 DWARF CFI，Windows 用 SEH，展开时调用 drop；`panic = "abort"` 可选。
6. **工具**：LSP 显示借用错误和生命周期；fmt 支持新语法。

## 3. 标准库

按 Rust 的 `std` 重写有所有权的版本：

- 核心：`Option`/`Result` 基本不变；`Box`、`Rc`、`Arc`、`Weak`、`Cell`、`RefCell`、`Cow`、`Pin`、`ManuallyDrop`、`MaybeUninit`、`alloc`。
- 集合：`String`、`Vec`、`HashMap`、`BTreeMap`、`VecDeque`、`BinaryHeap`，都改成值语义、实现 `Drop`。
- 系统：`io`、`fs`、`process`、`env` 改成阻塞调用；`net` 改成阻塞套接字；`thread` 是 OS 线程（`Builder`、`scope`、`park`）；`sync`（`Mutex<T>`/`RwLock<T>`/`Condvar`/`Once`/`OnceLock`/`LazyLock`/`Barrier`/原子/`mpsc`）建在 OS 原语上（futex、`os_unfair_lock`、SRWLock）。
- 异步：`future`（`Future`、`IntoFuture`、`ready`、`pending`、`poll_fn`）、`task`（`Context`、`Waker`、`RawWaker`、`Poll`、`Wake`）、`pin`。
- 去掉：`std::gc`、运行时（`std::rt` 的调度器、GC、netpoller）、`select`、`defer` 相关的 API、`unique`。
- 现在的非 Rust 模块（http、tls、json、regex、log、cli……）：
  - 同步的（json、regex、log、cli……）改成所有权写法；
  - http 现在建在绿色线程和 netpoller 上，要么改成阻塞的（同 `ureq`/`tiny_http`），要么搬到异步执行器之上（见第 5 节的决定）。

## 4. 迁移和自举（已定，2026-12-07）

- **编译器也移植到新语义，并用新语义自举**，最后删掉旧语义。
- **对用户是直接替换**：某个版本起只支持新语义，不提供两个版本共存。
- **过渡期内部两套并存**（自举决定的，无法避免）：新语义的第一个编译器只能由现在的编译器编出来，而现在的编译器自己是旧语义写的，要用旧 std。所以过渡期仓库里同时有旧 std（`lib/std`，只给编译器自己用）和新 std（`lib/std2`）；一个程序里的 crate 必须全是旧语义或全是新语义（有 GC 和没 GC 的代码不能链接到一起），由编译器按程序选择。
- **顺序**：
  1. 在现在的编译器里实现新语义（旧语义照常，用来编它自己）；
  2. 用新语义写 `lib/std2`；
  3. 把编译器的源码移植到新语义（约 11 万行：带环的数据结构改成 arena 加索引或 `Rc`/`RefCell`，借用检查要过）；
  4. 用第 1 步的编译器编出移植后的编译器，再用它自举到 stage2 == stage3；
  5. 删掉旧语义（类型检查里的 GC 引用、运行时、`lib/std` 换成 `lib/std2`、`defer`、`select`），发版；之后 `tools/bootstrap-version` 指向这一版。
- 测试（约 2.4 万行）按新语义改写，跟着各阶段走。

## 5. 已定的其余决定（2026-12-07）

1. **异步执行器**：std 带一个最小的。提供 `block_on`、一个多线程执行器，加上基于 epoll/kqueue/IOCP 的反应器（和 Rust 不同：Rust 的 std 不带）；std 的异步 IO（`net` 的异步套接字、计时器）和 http 建在上面。同步的 API（阻塞的 `io`/`fs`/`net`）照样有，同 Rust。
2. **panic 和 Rust 一样**：默认展开，展开时调用 `Drop`，`catch_unwind` 能接住；`panic = "abort"` 可在 navi.toml 里选。展开用 DWARF CFI（ELF、Mach-O）和 SEH（Windows），landing pad 由代码生成。

## 6. 分阶段

| 阶段 | 内容 | 验收 |
|---|---|---|
| A | spec 改写：所有权、借用、生命周期、`Copy`/`Drop`、auto trait、闭包捕获、async、panic 展开；`spec/std-diff.md` 按新 std 重写 | 覆盖第 1 节的每一项，你确认 |
| B | 前端：生命周期语法、类型里的区域、`Copy`/`Drop`/auto trait、move 闭包 | 带生命周期的类型检查测试 |
| C | MIR：移动检查、NLL 借用检查、drop 展开 | 常见的借用检查对错例子（参照 Rust 的 ui 测试） |
| D | 无 GC 的代码生成、全局分配器；panic 展开（landing pad、DWARF CFI、SEH） | 新语义的 hello world、集合、panic 时 drop，在 5 个平台 |
| E | `lib/std2` 的核心：alloc、`Box`/`Rc`/`Arc`/`Cell`/`RefCell`、集合、io、fs、env、process、OS 线程、sync | 原来 tests/run 里对应的用例按新语义改写后都过 |
| F | async：协程变换、`Future`/`Pin`/`Waker`；std 的执行器和反应器；net、子进程、标准输入只有异步的（用户 2026-12-08）；fs 是同步的，同 Rust（用户 2026-12-09） | 状态机的大小和正确性；异步 echo 服务端 |
| G | `lib/std2` 其余：http（异步）、tls、json、regex、log、cli…… | 原来的测试按新语义全部改写并通过 |
| H | 编译器移植到新语义 | 第 1 步的编译器编出它，测试全过 |
| I | 自举到 stage2 == stage3，删掉旧语义和 `lib/std`，发版 | CI 全绿，bootstrap-version 指向新版 |

## 7. 阶段 B 的做法（2026-12-07）

过渡期一个编译器同时做两种语义：编译它自己（旧语义，`lib/std`）和新语义的程序（`lib/std2`）。

- **按程序选语义**：`lib/std2` 的根文件写 `#![ownership]`（只有 std 能写），用这个 std 编译的程序的所有 crate 都按新语义检查和生成代码（`NAVI_STD=lib/std2`）。没有给用户的版本开关；阶段 I 删掉旧语义时连同这个属性一起删掉。
- **B1 语法**：生命周期（泛型参数 `<'a, T>`、`&'a T`、`&'a mut T`、约束 `T: 'a`、`'a: 'b`、`dyn Trait + 'a`、`impl Trait + 'a`、`for<'a>`、`'_`；`'a` 在泛型和类型的位置是生命周期，在 `loop`/`while`/`for`/块前面是标签）、`move` 闭包、`async fn`/`async {}`/`async move {}`、`.await`、`ref`/`ref mut` 模式、`union`、`unsafe trait`、`impl !Trait`。AST、导出数据的编码（`#[derive(Codec)]`）、`navi fmt`、`syntax::print` 跟着改。旧语义的程序里用到这些写法时报错（"需要所有权语义"）。
  - 已完成（2026-12-07）。约束是 `ast::Bound`（trait，带 `for<'a>` 和 `?`；或生命周期），`where` 的谓词分类型的和生命周期的；生命周期参数在 `Generics.lifetimes`、实参在 `GenericArgs.lifetimes`，都写在其余的前面。`async`、`await`、`move`、`ref` 是关键字，`union` 只在条目开头是。
  - parser 把每个文件里每种新写法第一次出现的位置记在 `SourceFile::own_syntax`，resolve 在程序的 std 没有 `#![ownership]` 时逐个报错（tests/resolve/err/ownership.navi）；`#![ownership]` 写在 std 以外的 crate 上也报错。`Crate.ownership` 是后面各阶段判断语义用的。
  - 只做了语法：`ref` 模式的绑定类型、带类型的 `self`（`self: Pin<&mut Self>`）、`move` 闭包的捕获在 B3/B4 做；`async`/`.await` 在类型检查时报"还没实现"（阶段 F）；`?Trait` 在约束里先被忽略（B4 的 `Sized`）；派生宏拿到的 `TypeInfo` 还没有生命周期参数（B5）；带标签的块（`'a: { break 'a v }`）还不支持。
  - `navi fmt` 的结果和 rustfmt 一致（tests/fmt/ownership.navi）。
- **B2 名字**：生命周期参数的作用域（条目的泛型、impl、`for<'a>`），未声明的生命周期报错；`'static`、`'_`。
  - 已完成（2026-12-07）。resolve 的 `Rib.lifetimes` 是一层声明的生命周期：条目和 impl 的泛型、`for<'a>`（约束、`where` 谓词、函数指针类型各自一层）；条目里的条目看不到外面的。报错同 Rust：未声明的（"use of undeclared lifetime name 'a"）、同一个列表里重名、遮蔽外层的（impl 的 `'a` 在方法的泛型里再声明）、把 `'static`/`'_` 当参数名。只在所有权语义的程序里查。
  - `lib/std2` 现在只有根文件的 `#![ownership]`；`tests/own/resolve/{ok,err}` 用它跑（tools/test.sh），同 tests/resolve。
  - 生命周期的使用还没有记下指向哪个声明：B3 给类型加区域时在 lowering 里按同样的作用域找。
- **B3 类型**：引用类型带区域（命名的参数、`'static`、推断的变量）；泛型参数里有生命周期；代换包括区域；类型检查时区域不参与相等比较（区域的约束由阶段 C 的借用检查求解）；省略规则在签名里生成区域参数。
  - 做法：
    - `types::Region`：`'static`、一个生命周期参数（每个参数一个 Def，`DEF_LIFETIME_PARAM`）、`for<'a>` 绑定的（de Bruijn 深度和序号，同 rustc：写在两处的 `for<'a> fn(&'a u8)` 是同一个类型）。
    - `Type.regions`：引用的区域、结构体和枚举的区域实参、`dyn` 的对象生命周期；函数指针的 `for<>` 绑定几个；`Type.erased` 是去掉区域后的同一个类型（没有区域的类型是它自己）。`TraitRef` 也有区域实参和绑定数。类型的共享表按区域区分。
    - 声明（签名、字段、impl 头、约束、关联类型、const/static）带区域地 lower 一次：原来的字段放去掉区域的（和现在一样），带区域的放进新字段（`FnSig.rsig`、`Field.rty`、`ImplInfo` 和 `Pred` 的），只有所有权语义的程序有。类型检查、MIR、单态化、代码生成只看去掉区域的，都不用改，"区域不参与相等比较"由此成立；阶段 C 的借用检查读带区域的（同 rustc：函数体里的区域先擦掉，借用检查时在 MIR 上重新编号）。
    - `Generics.lifetimes`（参数）和 `Generics.outlives`（`'a: 'b`、`T: 'a`）。代换也换区域参数。
    - 省略规则（同 Rust）：函数参数里没写的区域（`&T`、`'_`、`S<..>` 少写的）各是一个新的匿名参数；返回值里没写的：参数里恰好有一个区域时是它，有 `&self`/`&mut self` 时是 self 的，否则报 "missing lifetime specifier"；字段和类型别名里没写的报错；impl 头里没写的各是一个新的 impl 参数；const/static 里是 `'static`；函数体里的不带区域。没写对象生命周期的 `dyn Trait`：在 `&'a dyn Trait` 里是 `'a`，否则是 `'static`。区域实参的个数不对时报错。
    - 测试：tests/own/types/{sigs,err}，签名带区域地显示。
  - 已完成（2026-12-07），按上面的做法。区域就是一种类型 `K_REGION`（同 const 实参的 `K_CONST`）：泛型的区域实参放在 `args` 的最前面，引用、`dyn`、`impl Trait` 的放在 `ret`；生命周期参数的 Def 由类型检查建（`Generics.lifetimes`），代换按 Def 换区域。`Env.regions` 是 lowering 的模式（`RM_NONE` 是类型检查和旧语义的，不产生区域；`RM_FRESH`/`RM_OUTPUT`/`RM_STATIC`/`RM_ERROR`/`RM_BOUND` 是省略时怎么办），`Env.binders` 是外面的 `for<>`（函数指针类型、约束和谓词的 trait 各是一层，`Fn(&T)` 里省略的也绑在这一层）。省略得到的匿名参数按 rustc 借用检查的显示叫 `'1`、`'2`（impl 的和方法的接着编号）。tools/test.sh 现在也检查 `// sig:`（tests/types/sigs 原来就写着，没有查）。
  - 还没做：`impl Trait` 捕获哪些区域（Rust 2024 捕获所有的，阶段 C/F 定）；`dyn` 对象生命周期默认规则里 `Box<dyn T + 'a>` 以外按结构体约束推的那条；`Self: Trait<'a>` 的带区域版本（`self_trait_ref` 只给类型检查用的）。
- **B4 trait**：`Copy`、`Clone`、`Drop`、`Sized`（`?Sized`）、`Send`、`Sync`、`Unpin` 成为语言项；auto trait 按字段推导，`unsafe impl`、负 impl；`#[derive(Copy)]` 和它的合法性（字段都 `Copy`、没有 `Drop`）；`Drop` 的限制；闭包实现 `Fn`/`FnMut`/`FnOnce` 中的哪些由捕获方式推断。
  - 做法（和 B5 的 std2 一起做，先有 trait 才能测）：
    1. `lib/std2`：`marker::{Sized, Copy, Send, Sync, Unpin, PhantomData, PhantomPinned}`、`clone::Clone`、`ops::{Drop, FnOnce, FnMut, Fn}` 和运算符 trait、`option`、`result`、`cmp`，签名同 Rust；`Send`、`Sync` 是 `unsafe trait`，`Copy: Clone`，`Fn: FnMut: FnOnce`，`Output` 在 `FnOnce` 里。这些成为语言项（按 std 里的路径，旧 std 没有，旧语义不受影响）。
    2. `Sized`：每个类型参数和关联类型有隐含的 `Sized` 约束，写了 `?Sized` 的没有；trait 的 `Self` 没有。`str`、切片、`dyn` 不是 `Sized`，结构体看最后一个字段。`Sized` 不能手写 impl。
    3. `Copy`：内建的是数、`bool`、`char`、`!`、`&T`、原始指针、函数指针和函数项、元素都 `Copy` 的元组和数组；结构体和枚举要写 `impl Copy`（或 `#[derive(Copy)]`），检查每个字段都 `Copy`、没有 `Drop`。所有权语义里 `Clone` 的内建 impl 跟 Rust 一样（`&mut T` 不是 `Clone`）。
    4. auto trait（`Send`、`Sync`、`Unpin`）：没有手写的 impl 时按字段推（`&T: Send` 要 `T: Sync`，`&mut T: Send` 要 `T: Send`，原始指针不 `Send`/`Sync`，`dyn` 看有没有写这个约束）；递归的类型按 rustc 的做法当作成立（共归纳）。`unsafe impl Send for X {}` 和 `impl !Send for X {}` 覆盖推导；负 impl 只能用于 auto trait，不能有条目，同一类型的正负 impl 冲突报错。
    5. `Drop`：只能为结构体和枚举实现，impl 的泛型参数必须和类型的一样（不能只为 `S<i32>` 实现）；和 `Copy` 互斥；不能直接调用 `drop` 方法（"explicit use of destructor method"，用 `std::mem::drop`）。
    6. 闭包：按函数体里怎么用捕获的变量推出实现 `Fn`、`FnMut`、`FnOnce` 中的哪些（移出非 `Copy` 的捕获只有 `FnOnce`，改了捕获的到 `FnMut`，否则三个都是），同 rustc 的 upvar 分析；`move` 只改捕获方式不改种类。
  - 已完成（2026-12-07），按上面的做法（第 6 条按 rustc 的 upvar 分析简化：闭包体检查完后看有没有把捕获的非 `Copy` 变量或它的字段按值用掉，`move` 闭包提到的非 `Copy` 捕获都算；还不知道类型的按 `Copy` 算，剩下的由阶段 C 的借用检查报）。`K_CLOSURE` 的 `int` 为 1 表示只实现 `FnOnce`。语言项按 std 里的路径找（`marker::Sized` 等，旧 std 没有，所以旧语义不变）。`Sized` 的隐含约束加在 `Generics.preds` 里。
  - 还没做：闭包按捕获推 `Copy`/`Clone`/auto trait（类型里还没有捕获的类型：现在闭包不是 `Copy`/`Clone`，auto trait 都算有）；局部变量和参数必须 `Sized` 的检查；派生的 `Clone` 在所有权语义里要改写（现在拆开 `*self` 的副本，阶段 C 会报移出借用）。
- **B5 测试和最小的 std2**：`lib/std2` 先只有前端测试需要的部分（`Option`、`Result`、`Copy`/`Clone`/`Drop`/`Send`/`Sync`/`Sized`、`Fn` 系列、运算符 trait）；`tests/own/` 放新语义的语法、名字和类型检查的对错用例（`navi types-dump`，同 tests/types）。
  - 已完成（2026-12-07）：`lib/std2` 有 `marker`、`clone`、`cmp`、`mem`、`ops`、`option`、`result`、`prelude`（`-d checkstd` 检查无错）；tests/own/{resolve,types}/{ok,sigs,err}。

## 8. 进度和接手说明（2026-12-12）

**进度**：A–F 已完成，CI 5 个平台全绿（main ee872e6）。下一步是 **阶段 G**，还没有设计：先写 G 的设计文档（范围：http、tls、json、regex、log、cli……哪些照原样移植、哪些改成异步，用到的语言特性），用户确认后再写代码。之后是 H（编译器移植到新语义）、I（自举、删旧语义、发版）。

**各阶段的细节**（每份文档末尾有"已完成""还没做"）：

| 阶段 | 文档 |
|---|---|
| A | `spec/`（`spec/language.md`、`spec/std-diff.md`） |
| B | 本文第 7 节 |
| C | `docs/borrowck.md` |
| D | `docs/codegen-own.md` |
| E | `docs/std2.md`（E1–E7） |
| F | `docs/async.md`（第 6–9 节是实现） |

**留下没做的**：
- async 闭包：用户 2026-12-09 定的，等有了 GAT 再做（docs/async.md）。
- 编译器完全不看 `#[repr(...)]`（`packed`、`u8`、`transparent`、`align` 都被忽略，也不报错）。std2 里唯一受影响的 x86-64 `epoll_event` 已改写成三个 `u32`。H 之前要实现，至少对不支持的报错。
- 第 7 节 B3、B4 的"还没做"，各阶段文档里的"还没做"。

**怎么做**：
- 工作树 `~/.navi-wip/nb/mono`（`/Users/sunli/work/navi2` 是 main 的本地检出，由 CI 脚本快进，不在那里改）。每完成一步本地提交一次，提交信息不加 Co-Authored-By。
- 编译器：`tools/bootstrap.sh /tmp/p16/b` 得到 `/tmp/p16/b/stage2/navi`（从 tools/bootstrap-version 的发行版自举，约 5 分钟；/tmp 重启后会清空）。改了 compiler/ 后用它重编：`NAVI_STD=$PWD/lib/std /tmp/p16/b/stage2/navi build -o /tmp/p16/navd compiler`。
- 新语义的程序：`NAVI_STD=$PWD/lib/std2 navi build x.navi`。std2 的函数体只在用到时才检查，类型错误会变成 MIR 的崩溃或卡住，所以改了 std2 先跑 `navi build -d checkstd -o /tmp/x tests/own/run/hello.navi`（也加 `--target linux-x64`、`windows-x64` 等，看 cfg 分支）。调试：`-d asyncdump=名字`、`-d mirdump=名字`。
- 测试：`tools/test.sh <navi>` 是 CI 跑的全部（旧语义的 tests/run 等，加上 tests/own：说明见 tests/own/README.md）；`tools/ci_tests.sh <navi> <mode>...` 按运行时模式跑；`tools/wasm_test.sh <navi>` 是 js-wasm32。tests/own/{resolve,types,borrowck,mir} 里的文件带着行列号的标注，不要对它们跑 `navi fmt`。
- 一个阶段做完再推（中途不推）：先在本机跑 `tools/bootstrap.sh`（stage2 == stage3）和 `tools/test.sh`，然后 `git push origin HEAD:gc`，再 `~/.navi-wip/ciwatch.sh $(git rev-parse HEAD)`：等 CI，全绿时把 main 快进并推送。CI 失败时用 `gh api repos/sunli829/navi-lang/actions/jobs/<id>/logs` 看日志。本机只有 macOS arm64，Linux 和 Windows 的问题只能在 CI 上看到。
- 原则：总是选最好的设计，可以重构；编译器和运行时的问题照 Rust、Go、tokio 成熟的做法；设计上的取舍先问用户。
