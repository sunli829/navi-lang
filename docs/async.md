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
