# 阶段 D：所有权语义的代码生成

docs/ownership.md 的阶段 D。目标：所有权语义的程序（`NAVI_STD=lib/std2`）在 5 个平台上编译运行：没有 GC、没有调度器，值在栈上或由全局分配器分配，作用域结束时 drop，panic 时展开栈、逐帧 drop。验收：新语义的 hello world、drop 的顺序、`Box`、panic 时 drop、`catch_unwind`，在 5 个平台上跑通（tests/own/run，CI 也跑）。

用同一个后端（MIR → SSA → 机器码 → 自研链接器），按程序的语义选择：旧语义照旧，所有权语义走下面说的路径。阶段 I 删掉旧语义时，旧的那些部分一起删。

## 1. 后端去掉运行时

现在生成的代码处处假设 GC 和绿色线程运行时（std::rt）。所有权语义的程序（`Crate.ownership`）不要这些：

| 现在 | 所有权语义 |
|---|---|
| G 寄存器（arm64 x28、amd64 r14）常驻当前 G | 不保留，寄存器分配可以用 |
| 函数序言检查栈界限、不够时 `_navi_morestack` 复制栈 | 不检查：OS 线程的栈是固定的，越界撞到保护页（同 Rust） |
| 循环头的抢占检查 `_navi_poll` | 没有 |
| 写屏障 `OP_WB` | 没有 |
| 栈映射、函数表里的 GC 位图、静态区的 GC 位图 | 没有；函数表（`_navi_ftab`）和名字留着，给 panic 的栈回溯和展开用（第 4 节） |
| 序言清零指针字、`SLOT_DEFERS` | 没有（没有 defer） |
| 逃逸分析和装箱（`mir/escape`、`mir/boxing`）把局部变量搬到 GC 堆 | 不跑：值在帧里，借用检查保证引用不会比它活得长 |
| C 调用切到 G 的 C 栈、`enter_blocked`/`exit_blocked` | 直接调用（已经在 OS 栈上） |
| C 回调 `cb_enter`/`cb_exit` | 直接进入 |
| 入口：切到绿色线程栈、启动调度器 | `main`：设置命令行参数，调用用户的 `main`，以它的结果退出（第 5 节） |

后端里这些都按函数所在 crate 的语义判断（`Plan` 记下程序的语义）。

## 2. 值的表示

- **函数指针**（`fn(A) -> B`）：现在是 16 字节的（代码，环境）对；所有权语义里函数指针不带捕获，是一个代码地址（8 字节，同 Rust）。不带捕获的闭包转成函数指针时生成一个转接函数。
- **闭包**：闭包值就是它的环境元组（C5）。调用一个已知类型的闭包是直接调用它的函数体，第一个参数是环境（`Fn` 传 `&环境`，`FnMut` 传 `&mut 环境`，`FnOnce` 按值传）；单态化让泛型里的闭包调用也是直接调用。
- **`dyn Trait` 的 vtable**：照 Rust：`[drop_in_place, size, align, 方法…]`，每个方法一个代码地址，第一个参数是数据指针（现在是每个方法一对（代码，ctx））。`Box<dyn Trait>` 靠前三项释放。
- **调用约定**：沿用现在的内部约定（参数寄存器、`RET` 结果槽、`LOC` 调用位置），去掉 `CTX`（闭包的环境改为普通参数）。`extern "C"` 照旧按平台 C ABI。

## 3. 分配和 drop

- **全局分配器**：lib/std2 的 `alloc` 模块照 Rust：`GlobalAlloc`、`Layout`、`System`（`malloc`/`free`/`realloc`，大对齐用 `posix_memalign`；Windows 用 `HeapAlloc` 系列），`#[global_allocator]` 换掉它。编译器生成 `__navi_alloc`/`__navi_dealloc`/`__navi_realloc`，转到程序选定的分配器（同 Rust 的 `__rust_alloc`）。
- **`Box<T>`**：lib/std2 的 `boxed::Box`，用分配器分配和释放；`*b` 能 move 出值（同 Rust 的 Box 特殊规则）的支持在阶段 E 和集合一起做，D 先有 `Box::new`、解引用、drop。
- **drop 胶水**：编译器给每个需要 drop 的类型生成 `drop_in_place::<T>`：实现了 `Drop` 的先调用 `Drop::drop(&mut *p)`，再按声明顺序 drop 字段；枚举按当前的变体；数组和切片逐个；元组；闭包的环境；`dyn` 经 vtable。MIR 的 `Term::Drop` 编译成对它的调用。

## 4. panic 和展开

**照 Go 的做法，自己的展开器，不用系统的**（DWARF `.eh_frame` + libunwind、Windows SEH）。理由：

- 编译器生成了程序里所有能展开的帧：spec 规定 panic 不能穿过 C 的帧，到那里进程中止。所以用不到系统展开器的主要好处，也就是和 C++ 异常互通。
- 现在的函数表已经能沿帧指针链找到每一帧和它的函数（栈回溯就是这样做的）。
- 5 个平台一套做法；如果用系统展开器，要分别做 DWARF CFI 和 LSDA、Mach-O 的 `__unwind_info`、Windows 的 SEH 和 funclet，三套。
- Go 一直这样做，用户的规则是优先参照 Go。

做法：

1. **MIR 的清理路径**（C6 留下的）：每个可能 panic 的调用（`Term::Call`）和 `drop` 有一条 unwind 边，指向一串清理块。清理块按作用域 drop 当时活着的值（用 drop 标志），最后是 `Term::Resume`（继续展开）。
2. **调用点表**：每个函数在函数表里多一张表：调用的返回地址 → 着陆点（清理块的入口）。没有清理的调用不进表。
3. **展开器**（lib/std2 的 `panicking`，用 navi 写）：panic 时从当前帧沿帧指针链往上走，每一帧按返回地址查调用点表：
   - 有着陆点：恢复这一帧保存的 callee-saved 寄存器（帧的元数据里有它们保存的位置），设置 SP/FP，跳到着陆点；清理块跑完以 `Resume` 回到展开器，继续往上。
   - 碰到 `catch_unwind` 的帧：在那里停下，`catch_unwind` 返回 `Err(payload)`。
   - 碰到不在函数表里的帧（C 的帧）或者到了线程的底：打印消息和栈回溯，中止。
4. **panic 消息和退出**：没有被捕获时打印 `thread 'main' panicked at 文件:行:列:` 和消息，主线程退出码 101（同 Rust）。drop 的过程中再 panic，进程中止。
5. **`panic = "abort"`**（navi.toml 的 `[profile]`）：不生成清理路径和调用点表，panic 时打印后直接中止，代码更小。

js-wasm32 上没法沿栈展开：阶段 D 在 wasm 上只做 `panic = "abort"`；wasm 的展开（异常处理提案，或者现在旧语义用的返回码）以后单独做。

## 5. 程序入口和 std2 的最小运行时

- 入口（`rtgen` 的所有权语义版本）：C 的 `main(argc, argv)` → 记下参数 → 运行静态变量的初始化代码（statics 大多是常量求值得到的数据，有剩下的才在这里跑）→ 用户的 `main` → 它返回 `Result::Err` 时打印错误、退出码 1 → `exit`。
- lib/std2 在 D 里补上跑通测试需要的：`alloc`、`boxed::Box`、`ptr`/`mem` 的基本函数、`panicking`、`process::exit`/`abort`、`io::{print, println, eprintln}`（直接 `write` 到 fd 1/2，暂时不带缓冲）、`panic::{panic, catch_unwind, resume_unwind}`、`fmt` 的最小部分（模板字符串要用）。线程、集合、文件等是阶段 E 的。
- 栈溢出：D 里直接是段错误；阶段 E 加上保护页的信号处理，打印 `thread 'main' has overflowed its stack`（同 Rust）。

## 6. 步骤

| 步骤 | 内容 | 测试 |
|---|---|---|
| D1 | 后端的所有权语义模式（第 1 节）；函数指针和闭包的新表示、调用；入口；std2 的 `process`、`io::print*`、最小 `fmt` | tests/own/run：hello world、闭包、函数指针，5 个平台 |
| D2 | 全局分配器、`Box`、drop 胶水、新 vtable、`Term::Drop` 的代码 | drop 的顺序（作用域、赋值、部分 move、drop 标志）、`Box<dyn Trait>` |
| D3 | panic：消息、退出码 101、`panic = "abort"` | panic 的输出和退出码 |
| D4 | 展开：MIR 清理路径、调用点表、展开器、`catch_unwind`/`resume_unwind`、drop 中再 panic 中止、C 帧中止 | panic 时逐帧 drop 的顺序、`catch_unwind` |
| D5 | CI：tests/own/run 在 5 个平台的任务里跑 | — |

进度：

- D1 已完成（2026-12-08）。`Plan.own`（程序的语义）下后端：序言不查栈界限、循环头没有抢占检查、没有写屏障、不生成栈映射（没有函数表项）、序言不清零指针字和 `SLOT_DEFERS`、C 调用不切栈（`CallDesc.sys` 为 false）、不往 G 里存 Windows 的 last error，G 寄存器（arm64 x28、amd64 r14）交给寄存器分配（被调用者保存，用到就在序言里存）。入口 `gen_main_own`：C 的 `main` → `set_args(argc, argv)` → 运行时才能初始化的静态变量 → `main` → `exit(0)`；运行时函数只要 `panic_raw`、`panic_bounds`、`set_args`（`OWN_RUNTIME_ROOTS`），不找 `std::rt` 的 G/M 布局。MIR：构建时（`finish_func`，`Program.lower_own`）标 move、展开 drop、把 `[x; N]` 的循环展开（`mir/repeat.navi`：检查时是一个 `AGG_REPEAT` 聚合，同 rustc 的 `Rvalue::Repeat`），之后只做 simplify 和单态化（不做逃逸分析、装箱和其他优化）；后端里类型参数的值单态化后没有要 drop 的，`drop` 就是跳转（drop 胶水在 D2）。函数指针是代码地址（8 字节，经它调用不设 CTX）；闭包值是它的环境元组（`Info::closure_envs`/`closure_env`：按闭包表达式记下环境类型，布局、ABI 和后端的 `conc` 都把闭包类型换成它），闭包函数的环境是普通的第一个参数（`FnGen::ctx_env` 只在旧语义下为真）；单态化把对闭包值的调用改成直接调用闭包函数（`Fn` 传 `&环境`、`FnMut` 传 `&mut 环境`、`FnOnce` 按值），闭包是自己的实例（不再在创建它的函数里生成），没有捕获的闭包当函数指针时用转接函数（`Program::reify_thunk`）。lib/std2：`fmt`（`Formatter` 写到 fd，`Display`、`Debug`，基本类型的实现仍是编译器的内建 impl，调用 `fmt::rt`）、`io::{print, println, eprint, eprintln}`、`process::{exit, abort}`、`panic::Location`、`ptr`、`str`、`slice` 的基本方法、`intrinsics`、`sys`（C 的 `write`/`exit`/`abort`）、`rt::native`（panic 打印 `thread 'main' panicked at 文件:行:列:` 和消息，退出码 101）。顺带修了：`&mut` 实参传给声明为引用的参数时重借用而不是 move（rustc 的 reborrow coercion）；调用 `Fn`/`FnMut` 约束的类型参数或引用不 move 它，闭包里这样调用捕获的值不使闭包成为 `FnOnce`；std 缺少语法需要的 lang item（区间、`for`、模板字符串）时报错而不是悄悄得到 `{error}`；if 的 then 分支块记下类型（之前分支要强制转换时，比如两个不同长度的数组引用转成切片，MIR 里是 `{error}`，旧语义也有这个问题）。tests/own/run：hello world、闭包和函数指针、结构体/枚举/trait/静态变量/`impl Fn`、数组、寄存器压力、越界和溢出的 panic；macOS arm64 和 x64（Rosetta）上运行一致，linux 和 windows 交叉编译通过，在 D5 的 CI 里跑。还没做：函数项类型的值是零大小的（现在是一个代码地址）；`main` 返回 `Result`。
- D2 已完成（2026-12-08）。drop 胶水：`Program::drop_glue(T)`（mir/shims.navi）生成 `drop_in_place::<T>`：有 `Drop` 的先调 `Drop::drop(&mut *p)`，再按顺序 drop 各部分（结构体字段、枚举当前变体的字段、元组、数组逐个、闭包的环境），每部分调它自己的胶水；单态化把每个 `drop` 改成调用胶水（没有要 drop 的就是跳转），`drop_in_place::<dyn Trait>` 调 std2 的 `ptr::drop_dyn`（vtable 的第一项）。`ptr::read`/`ptr::write`/`mem::forget` 的内建函数由单态化改成普通 MIR（读 `*p`、不 drop 地写 `*p`、什么也不做）。vtable 照 Rust：`[drop 胶水, size, align, 方法…]`，经 dyn 调用不设 CTX；`size_of_val`/`align_of_val` 对 dyn 读 vtable、对切片按长度算。`Box<T>` → `Box<dyn Trait>` 是一种强制转换（`Box` 是 lang item，`MakeDyn` 的目标用 `mir::pointee`）；所有权语义下调用的期望结果类型只作为实参的提示（rustc 的做法：试着合一后回退），结果再强制转换，所以 `let b: Box<dyn T> = Box::new(x)` 可以写。全局分配器：std2 的 `alloc`（`Layout`、`GlobalAlloc`、`System`：malloc/calloc/realloc/free，大对齐用 posix_memalign，Windows 用 `_aligned_malloc` 系列）调用 `intrinsics::global_*`，它们编译成对固定符号的调用；程序的入口代码定义这些符号，跳到 `#[global_allocator]` 静态变量的方法（resolve 照 Rust 的展开生成 `__navi_global_alloc` 等函数）或 std 的 System（同 Rust 的 `__rust_alloc`；std 单独编译，所以要到链接时才选）。顺带修了：`let 模式 = 位置` 直接在位置上匹配，模式没有绑定的部分留在原处、随它 drop（之前整个值先 move 到临时值，在语句末尾就 drop 了）；引用转成原始指针不 move 引用。tests/own/run：drop 的顺序、drop 标志、`Box`、`Box<dyn Trait>`、全局分配器、dyn 调用。还没做：`dyn Fn` 的调用（vtable 里闭包的 `call`，和 `Box<dyn Fn>` 一起在阶段 E 做），`*b` 从 `Box` 里 move 出值（阶段 E）。
- D3 已完成（2026-12-08）。lib/std2：`panic::{panic, assert, assert_eq, unreachable}`（`#[track_caller]`，在 prelude 里）、`Location::caller()`、`Option::{unwrap, expect}`、`Result::{unwrap, expect}`（显示错误的 Debug）、`panicking::panic_at`（打印 `thread 'main' panicked at 文件:行:列:` 和消息；`assert_eq` 的消息同 Rust：`assertion `left == right` failed` 和两边的值）；编译器生成的检查（越界、溢出、除以零）也走它。`fmt` 有 `debug_struct`/`debug_tuple`/`debug_list`（`#[derive(Debug)]` 和内建的元组、数组的 Debug 用），`rt::lang` 有字符串和切片的比较（内建的 `PartialEq`/`Ord` 用）；`Option`、`Result` 派生 `Debug`。navi.toml 的 `[profile] panic = "abort"`（`Manifest.panic_abort` → `Entry` → `Plan`）：程序的入口数据里有 `_navi_panic_abort`，`intrinsics::panic_abort()` 读它，打印消息后 `abort()`（SIGABRT，退出状态 134），否则退出码 101（D4 改成展开）。还没做：`panic = "abort"` 时不生成清理路径（D4 的清理路径和调用点表在这种情况下省掉）。tests/own/run：unwrap、assert_eq 的 panic；tests/own/abort（项目）。
- D4 已完成（2026-12-08）。着陆点不进 SSA：单态化时（`drop` 还没变成调用之前）`movecheck::plan_unwinds` 用移动检查的数据流算出每个调用、`drop` 和断言处展开时要 drop 的东西（那里可能还有值的局部变量，后声明的先 drop；调用 move 走的实参、`drop` 掉的值不算；部分 move 后剩下的字段；取决于走哪条路的另加 drop 标志，`set_flags` 维护，`drop` 前清掉），记在 `Func.unwinds`，每项带它的 drop 胶水；后端把这些局部变量和标志放在帧里（不做 SSA 变量、不删它们的存储），调用和 panic 的 tag 记下着陆点的编号，函数体和桩之后在函数里生成着陆点的代码（读帧里的标志，以帧地址调胶水，最后调 std 的 `rt::native::unwind_resume`），函数表里该函数的记录是 `[帧大小, n, (返回地址偏移 << 32 | 着陆点偏移) × n]`（经 merge 合并）。std2 的展开器 `panicking::unwind`：沿帧指针链往上，每一帧按返回地址在 `_navi_ftab` 里查着陆点，查到就 `_navi_unw_jump(pc, fp, sp)`（sp = fp - 帧大小）跳过去；着陆点做完再从它的调用者接着展开；越过最内层 `catch_unwind` 的帧时 `longjmp` 回它（`_navi_setjmp`/`_navi_longjmp`，入口在所有权语义下也生成），`catch_unwind` 返回 `Err(payload)`；到了入口的帧（`_navi_stack_top`）还没有就退出码 101。展开中再 panic 就中止。`catch_unwind`、`resume_unwind`、`panic_any`、`any::{Any, TypeId}`（`TypeId` 是类型名的哈希）。顺带修了：实例化（`inline::Copier`）保留 `Move`（之前实例里都成了复制）；所有权语义的闭包体也经过 `finish_func`（之前没有标 move，有 drop 的捕获会 drop 两次）；`&mut` 接收者和传下去的 `&mut` 字段重借用而不是 move；比较运算借用两边而不是 move（`a == b` 是 `PartialEq::eq(&a, &b)`）；代码生成之后才做的实例不装箱。tests/own/run：展开时逐帧 drop 的顺序、`catch_unwind`、没有捕获时退出码 101、drop 标志、越界的 panic、`Box`、泛型、`resume_unwind`；macOS arm64 和 x64 一致。还没做：溢出检查的 panic（在语句里，不是终结符）不跑当前帧的着陆点（当前帧的值泄漏，展开照常继续；要像 rustc 那样把溢出检查做成 `Assert` 终结符）；drop 胶水自己没有着陆点（`Drop::drop` panic 时剩下的字段不 drop）；`panic(msg)` 的 payload 暂时是 `()`（有了 `String` 后是消息，阶段 E），`dyn Any` 的 `downcast`；`panic = "abort"` 时仍生成着陆点；panic 时不打印调用栈；捕获和展开的状态是全局的（阶段 E 有了线程后按线程）。
- D5 已完成（2026-12-08）。tests/own/run（和 tests/own/abort）是 tools/test.sh 的一部分，CI 在 5 个平台的 plain 和 one-thread 任务里都跑 test.sh，不用另加任务；js-wasm32 上所有权语义的程序报"还不支持"（`driver::owned_stop`）。
