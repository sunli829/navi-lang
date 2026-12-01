# 效果检查（设计）

## 目标

- 一套通用的编译期机制：某种"效果"（分配 GC 内存、让绿色线程停下……）从源头沿调用图传到调用者，标了禁止的函数如果可能带上这种效果就报错，并给出一条调用链。
- 现有的 `#[noheap]`（`compiler/src/mir/noheap.navi`）改成这个机制的一个实例：`#[forbid(heap)]`，检查的内容不变；`#[noheap]` 这个属性去掉，std 里的用法全部改写。
- 第一个新用途：`#[wasm_export]` 的导出函数没写 `promise` 却会阻塞时，编译期报错，提示加 `#[wasm_export(promise)]`（`docs/wasm-bindgen.md`）。
- 只在编译时有开销，不生成任何代码；程序里没有任何禁止标记时完全不运行。
- 第三方库不需要做任何标注：效果的源头都在 std 里，库函数只要调用到它们就会被找到。

参照 Go 编译器里同类的检查（`//go:nowritebarrierrec`、`//go:systemstack` 沿调用图检查）；Go 对 js/wasm 的阻塞没有编译期检查，只在运行时以死锁结束程序。

## 写法

```navi
// 源头：标在少数几个运行时函数上
#[effect(block)]
pub fn sleep_ns(ns: u64) { ... }

// 禁止：标在不能带这种效果的函数上
#[forbid(block)]
fn __wasm_export_greet(args: Vec<Value>) -> Result<Value, JsError> { ... }
```

- `#[effect(名字)]`：这个函数本身就有这种效果（源头）。
- `#[forbid(名字, ...)]`：这个函数和它调用的一切都不能有这些效果。
- 不再有 `#[noheap]`：原来写它的地方写 `#[forbid(heap)]`。
- 第一版只有 std 和编译器生成的代码使用这两个属性（`#[effect]` 只在 std 里允许）；以后需要时再考虑开放给用户自定义效果。

## 效果

| 效果 | 源头 | 看不到的调用（`dyn`、函数指针） | 禁止它的地方 |
|---|---|---|---|
| `heap` | 编译器认出：分配的内建函数、装箱的局部变量（现有 `noheap.navi` 的规则） | 算作可能有（保守：运行时必须保证不分配） | 运行时里不能分配的函数（原来的 `#[noheap]`） |
| `block` | `#[effect(block)]` 标的运行时函数（下表） | 算作没有（乐观：只报确定会阻塞的；漏掉的由运行时报错兜底） | `#[wasm_export]` 生成的非 `promise` 包装函数 |

每种效果自己决定看不到的调用怎么算，定义在编译器里（一张效果表：名字、源头怎么认、看不到的调用怎么算）。

### `block` 的源头

std 里让绿色线程停下、等别的事情的地方，最终都落在 `std::rt` 的这几个函数上：

| 运行时函数 | 上层 API |
|---|---|
| `sched::sleep_ns` | `thread::sleep`、定时器 |
| `sched::recv` / `recv_until`（阻塞的那条路） | channel 接收、`recv_timeout`、`js::Promise::wait` |
| `sched::send` / `send_until` | 有界 channel 发送 |
| `sched::run_select`（没有 `default`） | `select` |
| `sched::wait` / `wait_ns` | `Condvar`、`Barrier` 等 |
| `sched::join` | `JoinHandle::join` |
| `netpoll::wait` / `op_wait` | TCP、TLS、`http::Client` |
| `sync::Mutex::lock`、`RwLock::lock` / `read_lock` | 用户和第三方库拿的锁（见下） |

锁：

- **公开的锁要标**：`std::sync::Mutex::lock`、`RwLock` 的 `lock` / `read_lock` 标 `#[effect(block)]`。用户和第三方库的代码可能拿着它们去阻塞（拿着锁 `sleep`、等请求），这时另一个要这把锁的导出调用只能等 JS 那边的事情，所以导出函数拿了这些锁就要求 `promise`。
- **std 内部只做计算的锁不标**：stdout、env、rand、regex 的缓存、日志等，锁里只有同步的计算和同步的导入调用（`console.log`），从不拿着锁停下等外面的事情。js-wasm32 上只有一个线程、没有时间片抢占，持锁的线程在释放前不会让出；即使被 GC 暂停让出，它仍然可以运行，调度器在同一次 JS 调用里就让它释放了锁，导出调用不会因此回到 JS 还没完成。这些地方（约 20 个文件）改用一个 std 内部的、不标记的锁（`sync::Mutex` 的内部版本，只在 std 里用），`println` 这类不受影响。
- 运行时内部的锁（`obj_lock` 等）和事件循环自己的等待不标。

要先整理的两处（否则会误报）：

- `recv(c, dst, block: bool)` 用参数决定阻不阻塞，`try_recv` 也调它：拆成阻塞和非阻塞两个函数，只标阻塞的。
- `run_select` 带 `default` 时不阻塞：同样拆开。

## 分析

1. 在 MIR 上做（单态化、内联之后，和现在的 `noheap` 同一个位置），每个函数算出它可能带的效果集合；每种效果记一条见证：经过哪个调用、最终到哪个源头。
2. 调用的目标：直接调用就是那个函数；trait 方法按 `noheap` 现在的做法，取所有可能的实现（按 self 类型的头部筛选）；`dyn` 和函数指针按效果表的规则。
3. 只会 panic 的路径不算（`noheap` 现在的 `going_on`）：panic 之后程序不再往下走。
4. 递归和环：按强连通分量求不动点（`noheap` 现在用递归加备忘）。
5. 检查每个 `#[forbid]` 函数，报错位置在它的定义处；宏生成的包装函数，位置映射回用户写的 `#[wasm_export]`：

```
lib.navi:12:3: fetch_title may block: fetch_title → load → std::js::Promise::wait → (channel receive); export it with #[wasm_export(promise)]
```

### 单独编译的库

依赖的 crate 单独编译时，构建程序看不到它们的函数体。所以库编译时算出每个导出函数的效果集合和见证，和逃逸分析的摘要（`mir::escape::Summary`）一起存进缓存；构建程序时，对库函数的调用直接查摘要。见证里库内部的那段调用链按摘要里存的名字打印。

### 开销

- 程序里没有 `#[forbid]` 时不运行（库的摘要照常算，量和逃逸摘要相当，只在有效果时才存）。
- 运行时没有任何开销：只检查、报错，不生成代码。

## 运行时报错（兜底）

编译期看不到的阻塞（经过 `dyn`、函数指针），由运行时报清楚：

1. G 停下时记一个等待原因（同 Go 的 `waitReason`）：`sleep`、channel 接收或发送、`select`、等待队列、join、网络、Promise。每次停下多写一次内存。
2. 胶水发现非 `promise` 的导出调用回到 JS 时还没完成，就调用 navi 导出的报告函数：找到停下的那个 G，取它的等待原因和栈上的几层函数（复用 panic 回溯），生成错误信息；JS 一侧抛出 `Error`：

```
Error: fetch_title blocked (waiting for a Promise) in a call from JS:
    std::js::Promise::wait   lib.navi:40
    load                     lib.navi:31
    fetch_title              lib.navi:12
  export it with #[wasm_export(promise)], which returns a Promise.
```

3. 这次调用标记为已放弃：那个 G 以后等到了继续跑完，结果丢掉；另起一个事件处理 G，之后的调用照常工作（现在事件处理 G 只有一个，它停住后整个库就卡住了）。

Go 在这种情况下以 `fatal error: all goroutines are asleep - deadlock!` 结束整个程序。

## 分步计划

1. **通用机制**：效果表、`#[effect]`/`#[forbid]`、MIR 上的分析和见证、报错；`noheap.navi` 改写成 `heap` 效果；std 里的 `#[noheap]`（16 处，都在运行时里）全部改成 `#[forbid(heap)]`，`#[noheap]` 从编译器认识的属性里去掉（写它报未知属性）；检查的内容不变，报错信息加上调用链。测试：`tests/ui/noheap.navi` 改成 `#[forbid(heap)]`。（自举用的 v0.0.10 不认识 `#[forbid]`，按未知的函数属性忽略，所以 stage1 编 std 时不做这项检查，stage2 起照常检查。）
2. **`block` 效果**：拆开 `recv`、`run_select` 的阻塞和非阻塞两条路；标上表里的源头和公开的 `Mutex`/`RwLock`；std 内部只做计算的锁换成内部的不标记的锁；`#[wasm_export]` 给非 `promise` 包装函数生成 `#[forbid(block)]`。测试：`tests/derive/badjs` 加会阻塞的导出函数（直接、经过第三方 crate、经过 trait 方法）；`try_recv`、带 `default` 的 `select` 不报。（2026-12-01 完成，和第 3 步一起：运行时 `sleep_ns`、`join`、`send`、`send_until`、`recv_wait`（`recv` 的等待那条路）、`recv_until`、`netpoll::wait`/`op_wait`，以及 `Mutex::lock`、`RwLock` 的 `lock`/`read_lock`、`Condvar` 的 `wait`/`wait_timeout`、`Barrier::wait`、没有 `default` 的 `select`（编译器改为调用 `select_wait`，有 `default` 的调用 `select_now`）标 `#[effect(block)]`；`Once`/`OnceLock`/`LazyLock` 不标（只在别的线程正在初始化时等）；std 内部只做计算的锁（env、标准输出的格式化、日志输出、rand、regex 的池、unique）改用不标记的 `lock_inner`/`read_lock_inner`；无界 channel 的 `send` 不阻塞，所以 `sync_channel` 改为返回 `SyncSender`（同 Rust 的 `mpsc`），`Sender` 的 `send` 走不标记的 `send_now`；`try_recv` 和 `recv` 分成两个运行时函数。`#[wasm_export]` 给非 promise 的函数和类的方法生成 `#[forbid(block, note = ...)]`，报错时去掉包装函数自己的名字。测试：`tests/derive/blockjs`（直接、经过第三方 crate、经过 trait 方法、`Mutex`、有界 `send`、类的方法；无界 `send`、`try_recv`、带 `default` 的 `select`、`println`、经过函数值的调用不报），开关构建缓存的结果相同。）
3. **库的摘要**：效果集合存进单独编译的库的摘要；测试：阻塞发生在单独编译的依赖里，开关构建缓存各一次。（2026-12-01 完成：单独编译的 crate 在构建时为每个可能阻塞的函数存一条调用链（`Program::effects`，`libcache` 里放在逃逸摘要之后），构建程序时对这些函数的调用直接查它。）
4. **运行时报错**：等待原因、报告函数、放弃的调用、新的事件处理 G；测试：`tests/wasm/export_lib` 里经过函数指针阻塞的导出函数，报错信息和之后的调用。（2026-12-01 完成。和上面的设计不同的地方：运行时没有带函数名的回溯（panic 也不打印栈），所以报告不在 navi 里拼：调度器在没有可运行的 G、要回到 JS 时（`rt::js::events_stuck`），如果处理事件的 G 停在一次调用里，就把等待原因和它各帧的代码地址交给胶水（导入 `js_event_stuck`），胶水按模块的 name 段把地址换成函数名、拼出 `Error`；名字是符号去掉前缀和哈希，没有模块路径和行号（之后由 `docs/traceback.md` 第 3 步改为 navi 按调用栈的表写出帧的文本，带完整路径和行号）。帧从说明等待原因的函数开始（`sched::wait_reason` 记下调用者的帧，按到栈顶的距离存，栈移动后仍然有效），到导出函数的包装函数为止。等待原因：sleep、channel 收发、select、join、锁、Condvar、Barrier、网络；`Promise::wait` 显示为 channel 接收，帧里有 `wait_promise`。接替的 G 是预先停着的备用 G（调度器的记录上不能新建 G），它接手后再起一个备用的；被放弃的调用返回后，结果丢掉，那个 G 结束。`Func` 阻塞时同样处理（提示不同）。navi 正在调用 JS、JS 又回调进来时阻塞，那次 JS 调用没法继续（JS 等它，navi 等 JS），程序结束（同 Go 的死锁）；原来是 wasm 的 `unreachable` trap，看不出原因，2026-12-01 起胶水打印 `fatal error: <函数> blocked (<原因>) in a call from JS made inside a call from navi to JS:`、调用栈和改法，再以 2 退出（`rt::js` 记下嵌套回调所在的 G：`callback_begin`/`callback_end`）。同时修了两处：JS 调用的包装（`calling`）把程序退出（`NaviExit`）当成 JS 异常交回 navi，现在照常往上传；生成库的 JS 时读的 `navi_wasm.js` 没记进构建缓存的源文件，改了它缓存仍命中旧的 JS。测试：`tests/wasm/export_lib` 的最后一步 `call_back(() => m.dozes(30))`。测试：`tests/wasm/export_lib` 的 `dozes`（经过函数值 sleep）和 `waits`（经过函数值等 JS 的 Promise）：报错信息、之后的调用照常、被放弃的调用之后跑完；`tests/wasm/js.navi` 的 `blocking_func`。）

每一步跑全部测试、wasm 测试、自举定点，量编译器自举的时间（不应有可见的变化）。
