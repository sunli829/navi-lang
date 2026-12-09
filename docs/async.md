# 阶段 F：async（2026-12-09，用户确认）

用户的决定（2026-12-09）：异步的网络和进程直接在 `std::net`、`std::process`（没有阻塞版本，API 同 tokio::net/tokio::process）；`AsyncRead`/`AsyncWrite` 照 tokio 的（`ReadBuf`，`AsyncReadExt`/`AsyncWriteExt`）；反应器由空闲的工作线程轮询（同 Go 的 netpoll、tokio），不单设线程。

docs/ownership.md 的阶段 F。目标：`async fn`/`async {}`/`.await` 同 Rust；std 带执行器、反应器和异步 IO；网络、子进程、标准输入只有异步的（用户 2026-12-08），fs 是同步的（用户 2026-12-09）。验收：状态机的大小和正确性测试；异步 echo 服务端（多客户端、超时）在 5 个平台通过。

## 1. 语言（编译器）

同 Rust：

- `async fn f(..) -> T` 是 `fn f(..) -> impl Future<Output = T>`，参数全部 move 进 future（生命周期同 Rust：返回的 future 捕获所有输入生命周期）；`async {}`、`async move {}` 是匿名 future 类型（同闭包，每处一个类型，带捕获）。
- `.await` 只在 async 里；等待的是 `IntoFuture`。
- trait 里的 `async fn`（同 Rust 1.75：静态分发，返回位置的 `impl Future`；不可经 `dyn` 调用）。
- async 闭包（`async || {}`，Rust 1.85）放到最后，时间不够就推后。

**实现：MIR 上的协程变换**（同 rustc 的 generator transform）：

1. 类型检查：async 块/函数体按普通函数体检查，`.await` 的类型是 `<F as IntoFuture>::Output`；async 块的类型是一个新的 `K_FUTURE`（带捕获，像闭包），它 `impl Future<Output = T>`，按捕获推导 `Send`/`Sync`/`Unpin`（不 `Unpin`）。
2. 建 MIR：async 体建成一个"协程体"，`.await` 降成 `loop { match Future::poll(Pin::new_unchecked(&mut fut), cx) { Ready(v) => break v, Pending => yield } }`，`yield` 是 MIR 的新终结符 `Yield { resume }`。
3. 借用检查照常（跨 `yield` 借用本地变量是允许的：状态机被 `Pin` 住，地址不变；同 rustc 对 async 的处理）。
4. 变换：活性分析找出跨 `yield` 活着的局部变量，放进状态机结构体（按变体分配，互不同时活着的变量共用存储，同 rustc 的布局优化）；生成 `poll(self: Pin<&mut Self>, cx)`：按状态 `switch` 跳到恢复点，`yield` 处存状态返回 `Pending`，返回处设"已完成"返回 `Ready`；完成后再 poll 则 panic（"`async fn` resumed after completion"，同 Rust）。
5. drop：状态机的 drop glue 按当前状态 drop 活着的变量；panic 时展开和 drop 同 D4（着陆点在 poll 里）。
6. 大小：`size_of` 状态机是最大变体加判别值；测试对照 rustc 的结果（同样的 async 体）。

## 2. std 的核心（`std2`）

- `future`：`Future`、`IntoFuture`、`ready`、`pending`、`poll_fn`，以及 `join`/`select` 的函数版本（Rust 的 `join!`/`select!` 是宏：`future::join(a, b)`、`join_all`、`select` 返回 `Either`）。
- `task`：`Context`、`Poll`、`Waker`、`RawWaker`、`RawWakerVTable`、`Wake`。
- `pin`：`Pin` 的全部 API，`pin::pin(v)`（Rust 的 `pin!`）。

## 3. 执行器和反应器（照 tokio 的多线程运行时 + Go 的 netpoller）

- `task::block_on(fut)`：在当前线程上运行到完成；第一次用到时启动执行器。
- `task::spawn(fut) -> JoinHandle<T>`（`Send + 'static`）：工作窃取调度（每个工作线程一个本地队列 + LIFO 槽 + 全局队列，同 tokio/Go），工作线程数默认 CPU 数（`NAVI_WORKERS`）；`JoinHandle` 是 Future，`abort()`，panic 时 `join` 得到 `Err(JoinError)`。
- `task::spawn_blocking(f)`：阻塞调用的线程池（fs 在 async 里用它）。
- 反应器：epoll（Linux）、kqueue（macOS）、IOCP（Windows），由空闲的工作线程轮询（同 Go 的 netpoll）。
- 计时器：`time::sleep`、`sleep_until`、`timeout`、`interval`（分层时间轮，同 tokio）。

## 4. 异步 IO

- `io`：`AsyncRead`、`AsyncWrite`、`AsyncBufRead`、`AsyncSeek` 和扩展 trait（`read`、`read_exact`、`read_to_end`、`write_all`、`lines`……），`BufReader`、`BufWriter`、`copy`。
- `net`：`TcpListener`、`TcpStream`（`into_split`）、`UdpSocket`、`lookup_host`、地址类型（`IpAddr`、`SocketAddr`、`ToSocketAddrs`，地址类型本身是普通值）。
- `process`：`Command`、`Child`（`wait`、`wait_with_output`、管道是异步的）。
- 标准输入：`io::stdin()` 是异步的；标准输出、错误保持同步（`println` 等）。
- 同步原语：`sync::mpsc` 之外加异步的通道（`oneshot`、有界/无界 `mpsc`）和异步 `Mutex`/`Notify`（同 tokio::sync）。

## 5. 步骤

| 步骤 | 内容 |
|---|---|
| F1 | 编译器：async 块和函数的类型、`.await`、`Yield` 终结符、协程变换、状态机的 drop 和展开、Send 推导；`std::future`/`task`/`pin` 的核心；一个简单的 `block_on`（单线程、`Wake` 用 park） |
| F2 | 多线程执行器（工作窃取、`spawn`、`JoinHandle`、`spawn_blocking`）、反应器（epoll/kqueue/IOCP）、计时器 |
| F3 | 异步 IO：`net`、`process`、`stdin`、`AsyncRead`/`AsyncWrite` 及其工具；异步通道和锁 |
| F4 | trait 里的 `async fn`；async 闭包（可推后）；`tests/run` 里网络、进程、通道相关的用例按新语义改写；echo 服务端；5 个平台 |

## 6. F1 的实现（进行中）

- 语法和类型：`async fn` 在 resolve 时脱糖成返回 `impl Future<Output = T>` 的普通函数，函数体是 `async move { let 参数模式 = 参数; 原函数体 }`（块的位置记为函数名的位置）；async 块的类型是 `K_CLOSURE`（`int == 2`），签名 `fn() -> T`，内建 `Future`，不 `Copy`/`Clone`/`Unpin`；`impl Trait` 返回类型的约束在检查函数体之前登记（同 rustc 的 item bounds），async 块的 `Output` 由期望类型给出（函数体内的 `impl Future<Output = T>`、`dyn Future`、或待定变量上的 `Future` 约束）。
- 建 MIR（`mir/coroutine.navi`）：async 块的体是一个闭包函数（参数 1 环境按值、参数 2 `&mut Context`），值是 `(状态, 环境)`；`.await` 降成 poll 循环，`Pending` 时调用 `intrinsics::coroutine_yield`。借用检查、移动检查、drop 细化照常。
- 变换（drop 细化之后，`build::finish_func`）：先按局部变量规划落地垫（`movecheck::plan_unwinds`），再做活性分析：在挂起点之后还要用的、挂起时被借用且未 `StorageDead` 的、挂起时 drop future 要 drop 的（该挂起点落地垫上的位置和标志），放进 future（状态、环境之后）；它们的位置改写成 `(*self.pointer).k`，落地垫的位置也一样改写（后端的落地垫支持"字段再解引用"的位置），所以 poll 里 panic 时原地 drop。挂起点存状态返回 `Pending`，返回处存"已完成"返回 `Ready`；入口按状态跳转，运行期间状态是"已中毒"，再 poll 已完成或已中毒的 future 时 panic（"`async fn`/`async block` resumed after completion/panicking"，同 Rust）。另生成 drop 函数（`Func::coroutine_drop`）：未开始时 drop 环境，挂起点 k 时执行该点落地垫的 drop。`simplify` 保留预先规划的落地垫（块号随之重排，带落地垫的块不再合并）。
- 调用：`Future::poll` 的内建实现和 drop glue 都经由 `mono::own_closure_call` 直接调用 poll 函数和 drop 函数（泛型宿主的实例里各有一份）。
- `Send`/`Sync`：类型检查时闭包和 async 块的内容未知，先认为满足（`impl Trait` 看背后的类型，同 rustc 的 auto trait 泄漏）；这类选择不进缓存；生成代码时（mono）对具体函数里的调用、以及泛型实例里本函数创建的闭包，按已知内容重查 where 子句里的 `Send`/`Sync`，不满足时在调用处报错（"future cannot be sent between threads safely: it holds a Rc<i32>, which is not Send"）。测试在 `tests/own/builderr`。
- `task::block_on`：单线程，waker 唤醒时 unpark。
- 诊断：`-d asyncdump=name` 打印每个 async 块存进 future 的变量。

- 布局（同 rustc）：状态（u8，挂起点多于 253 个时 u32）、环境、在多个挂起点保存的变量（或与别的挂起点的变量存储冲突的：按 MaybeRequiresStorage，写入或借用起、整体移走/drop/StorageDead 止；两者冲突时冲突多的进前缀，同 rustc 的贪心），按对齐从大到小排；然后每个挂起点独有的变量组成一个元组，各挂起点的元组放在同一偏移（`Ctx::tuple_overlap`：元组类型的末尾 n 个元素共用存储）。`.await` 的值先放进临时变量，被等待的 future 结束后才移进目标，所以目标不与它冲突（同 rustc 的 `match into_future(x) { mut __awaitee => loop {..} }`）。`tests/own/run/async_sizes` 对照 rustc 1.100：add 48/40、twice 88/80、seq 64/56、nested 80/64、big 112/112、after_big 120/128、f 136/152——rustc 把各挂起点的变量摊平、按对齐填进前缀之后的空隙，我们每个挂起点一个元组，多出一个字以内。

- `std::future`：`join`、`join3`、`join_all`、`select`（返回 `Either`，同 futures crate）。`select` 在 navi 里原是关键字（旧语义的 channel select），现在只有表达式位置的 `select {` 是 select 表达式，别处是普通名字（`token::keyword`、parser 的 `at_select`）。

- `pin::pin(v)`（Rust 的 `pin!`）：std2 里的 `#[intrinsic]`，建 MIR 时造成 `Pin { pointer: &mut 临时值 }`；它的参数按“延长的 `&` 的操作数”处理（`Builder::extending`），所以 `let f = pin::pin(fut);` 的临时值活到块结束，语句里的活到语句结束（`mir::coroutine::pin_call`）。

## 7. F2 的实现

- 运行时（`lib/std2/src/task/executor.navi`，同 tokio 的多线程运行时和 Go 的调度器）：第一次用到时启动 `NAVI_WORKERS`（默认 CPU 数）个工作线程（都叫 `async-worker`，同 tokio 的 `tokio-runtime-worker`），活到进程结束。每个工作线程一个本地队列和一个“下一个运行”槽（运行中的任务唤醒的任务放这里；连续用 3 次后让给队列，同 tokio），外加全局注入队列（非工作线程调度的任务）；每 61 个任务先看一次全局队列和计时器（同 Go/tokio）；没活时从别的工作线程的队列尾部偷一半。空闲时：一个工作线程阻塞在轮询器上（超时为下一个计时器），其余睡在条件变量上；新工作先唤醒睡着的，没有就唤醒轮询器；轮询器返回时若有睡着的就唤醒一个接班轮询。本地队列现在是带锁的 `VecDeque`（以后可换成 tokio 的无锁环形队列）。
- 任务：`Arc<Task>`，状态字（已排队/运行中/运行中被唤醒/完成/已取消）+ 类型擦除的 `Pin<Box<dyn Future<Output = ()> + Send>>`。用户的 future 包在 `TaskFuture` 里：poll 时 `catch_unwind`，结果（或 panic）写进 `JoinHandle` 共享的 `JoinState`；被 drop 时还没结果就写 `Cancelled`，所以 `abort`（置取消位并调度，工作线程 drop 它的 future）得到 `JoinError::Cancelled`。`JoinHandle`（`abort`、`is_finished`、`abort_handle`、`id`）、`AbortHandle`、`JoinError`（`is_cancelled`、`is_panic`、`into_panic`、`try_into_panic`，Display 同 tokio）、`Id`。
- `spawn_blocking`：线程池（最多 512 个，空闲 10 秒退出，同 tokio），任务以 `Box<dyn Job + Send>`（`fn run(self: Box<Self>)`）排队。`block_on` 在工作线程上调用会 panic（同 tokio）。`yield_now`。
- 轮询器（`sys/poller.navi`）：kqueue（`EVFILT_USER` 唤醒）、epoll + eventfd、IOCP（`PostQueuedCompletionStatus` 唤醒）；fd 注册（边沿触发）的接口留给 F3。
- 计时器（`task/timer.navi`）：tokio 的分层时间轮（6 层 × 64 槽，1 ms 一格，每层一个占用位图）；`time::sleep`、`sleep_until`、`Sleep::reset`、`timeout`/`timeout_at`（`Elapsed`）、`interval`/`interval_at`（错过的 tick 立即补上，同 tokio 默认的 Burst）。计时器早于轮询器当前的超时时唤醒轮询器。
- 编译器为此补的：dyn 方法支持 `self: Pin<&mut Self>`、`Pin<&Self>`、`Box<Self>` 接收者（`coherence::dyn_receiver`；mono 的 `dyn_receivers` 把包装里的胖指针拿出来传，被调实现拿到数据指针）；闭包里 `&mut` 接收者和传给 `&mut` 形参的实参是重借用（FnMut，同 Rust），不是移动；单独编译的 crate 里返回 `impl Trait` 的函数（async fn 都是）在用户单元里也从导出的函数体构建（它的 async 块、闭包的布局和代码在这里才知道），合并目标文件时同名符号只留一份；async fn 的函数体总是导出。
- 测试：`tests/own/run/async_runtime`、`async_runtime_load`（NAVI_WORKERS 取 1、2、3、8 各跑数十次无挂起）、`tests/own/builderr/spawn_send`。

## 8. F3 的实现

用户 2026-12-09 定：异步的通道和锁放在 `std::sync::aio`（`std::sync` 的名字是阻塞版的）。照此，和同步版撞名的异步 IO 工具放在 `std::io::aio`；不撞名的 trait 在 `std::io`。

- 驱动（`task/driver.navi`，同 tokio 的 ScheduledIo）：注册的描述符（边沿触发，读写都关注）有一个就绪字（可读、可写、读端关闭、写端关闭，加事件计数）和读、写两个 waker；操作在就绪时直接试，遇到 WouldBlock 就清掉看到的就绪（除非其后来了新事件）并等下一次事件。注册表按 token（下标 + 代数）。忙碌的工作线程每 61 个任务非阻塞地看一次轮询器（同 tokio）。关闭按方向区分（kqueue 写过滤器的 EV_EOF 只是写端）。
- Windows：同 mio，打开 `\Device\Afd` 并挂到 IOCP，每个 socket 的基础 socket 发一个 `IOCTL_AFD_POLL`；报告过的方向不再轮询，直到驱动层遇到 WouldBlock 时 `rearm`；要多轮询一个方向时取消现有的再重发。（只在 CI 上验证。）
- `std::io`：`ReadBuf`（基于已初始化的字节，没有 MaybeUninit 版本）、`AsyncRead`、`AsyncWrite`、`AsyncBufRead`、`AsyncReadExt`（read、read_exact、read_to_end、read_to_string）、`AsyncWriteExt`（write、write_all、flush、shutdown）、`AsyncBufReadExt`（read_until、read_line、lines），以及 `&[u8]`、`Vec<u8>`、`&mut T`、`Box<T>`、`Pin<P>` 的实现；`io::stdin()` 是异步的（在阻塞线程池上读，同 tokio）。`std::io::aio`：`BufReader`、`BufWriter`、`Lines`（`next_line`）、`copy`、`split`、`empty`、`sink`，扩展方法的 future 类型。
- `std::net`：地址类型（旧 std 的，改成 Copy）、`ToSocketAddrs`（字面地址直接给，主机名在阻塞线程池上 getaddrinfo）、`lookup_host`、`TcpListener`（bind、accept、local_addr、ttl）、`TcpStream`（connect、读写、`split`、`into_split`（写半边 drop 时关写端）、`readable`/`writable`、`try_read`/`try_write`、`peek`、nodelay、ttl）、`UdpSocket`（bind、connect、send/recv、send_to/recv_from、peek_from、broadcast、ttl）。Unix 用非阻塞 socket（macOS 设 SO_NOSIGPIPE，Linux 发送带 MSG_NOSIGNAL），Windows 用 Winsock（FIONBIO）。
- `std::process`：`Command`（arg、args、env、envs、env_remove、env_clear、current_dir、stdin/stdout/stderr、kill_on_drop、spawn、status、output）、`Child`（id、wait、try_wait、start_kill、kill、wait_with_output、stdin/stdout/stderr 字段）、`ChildStdin`/`ChildStdout`/`ChildStderr`、`Stdio`、`ExitStatus`、`Output`。等待在阻塞线程池上（同 Go 每个等待占一个线程）；Unix 的管道设成非阻塞挂到反应器上，Windows 的匿名管道不能轮询，经阻塞适配器（`io::blocking::Blocking`，同 tokio：读写在阻塞线程池上，写是后台写、flush 时等）。
- `std::sync::aio`：`Semaphore`（公平，按顺序分配；acquire、acquire_many、try_acquire、acquire_owned、close）、`Mutex`/`MutexGuard`/`OwnedMutexGuard`、`RwLock`（基于信号量，同 tokio）、`Notify`（notify_one 无人等时留一个许可，notified 被唤醒却被丢弃时转给下一个）、`oneshot`、`mpsc`（`channel(n)` 有界：发送等空位；`unbounded_channel`）。
- 编译器为此修的：闭包里方法调用的 `&mut` 实参是重借用（上次只改了函数调用）；类型参数自己的 auto trait 不走内建规则（以前把同一个义务推回去，类型检查死循环）；`impl Trait` 的隐藏类型按全部泛型参数替换（impl 的参数没被替换）；返回类型里带生命周期的 `impl Trait`（`async fn f(&self) -> G<'_>`）在检查函数体时去掉区域再比较和登记约束；mono 里闭包/async 块的宿主实例按需创建（drop glue 可能先于宿主的调用被处理）；Send 报错会追到 `impl Trait` 背后和结构体字段里的具体类型。
- 测试：`tests/own/run/async_net`、`async_process`（以自身为子进程，各平台可跑）、`async_sync`、`async_lifetimes`。

## 9. F4

- trait 里的 `async fn`（同 Rust 1.75）：必需方法和默认实现都可以（默认实现的 `impl Future` 背后的类型是 trait 方法自己的函数体给的，按 Self 和泛型参数替换：`query::trait_hidden`）；静态分发；返回 `impl Trait` 的方法不能经 `dyn` 调用（类型检查时报错，剥掉引用后看接收者）。测试 `tests/own/run/async_traits`、`tests/own/types/err/async_dyn`。
- async 闭包（`async |x| ..`、`AsyncFn` 系列）：用户 2026-12-09 定，等有了 GAT（泛型关联类型）再做——它的调用返回借用闭包自己的 future（`CallRefFuture<'a>`）。在那之前写 `|x| async move { .. }`。
- `tests/run` 里属于 F 的五个文件改写进 `tests/own/test`：`net`、`net_deadline`、`http_timeout`（std2 没有 http：用 TCP 和 `time::timeout` 写同样的行为）、`chan_many`（mpsc 只有一个接收端：一万个任务共用加锁的接收端、信号量、Notify）、`env_process`（以测试程序自己为子进程，各平台可跑）。改写中发现并修了：同一 socket 同方向多个等待者（驱动改为每个方向一个 waker 列表，同 tokio）；`?` 作用在还没推断出的类型上时先求解待定义务（`match timeout(..).await { Ok(x) => x?, .. }`）；`Stdio` 可由 `ChildStdin`/`ChildStdout`/`ChildStderr` `try_into` 得到（tokio 的；管道从反应器上摘下、改回阻塞）；`ExitStatus` 的显示同 Rust（`signal: 9 (SIGKILL)`，Windows `exit code: N`）；movecheck 预先收集函数里出现的所有位置（以前漏了借用、drop 等处的位置，检查时越界）；`&M`（单元结构体、变体）不再当作位置表达式，能被提升或延长；`let d: &dyn T = &M;` 因此可用。
