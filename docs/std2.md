# 阶段 E：lib/std2 的核心

docs/ownership.md 的阶段 E。目标：所有权语义的 std 有 Rust 程序常用的核心部分，`tests/run` 里对应的用例按新语义改写后在 5 个平台都过。异步（F）、http/tls/json 等（G）不在这里。

做法同前面：每一步在本机做完、提交，整个阶段做完验证一次、推送一次。std2 的 API 照 Rust std（名字、签名、语义），不同的地方记进 spec/std-diff.md；实现能照搬现在 `lib/std` 的就照搬（算法、平台调用），改成所有权写法。

## 1. 先补编译器（E1）

D 留下的、std 离不开的：

- **模板字符串**：`` `x = ${x}` `` 的类型是 `fmt::Arguments<'a>`（借用插进去的值，同 Rust 的 `format_args!`）；`.to_string()` 得到 `String`。格式说明（宽度、精度、对齐、`#?` 等）照现在的实现。
- **`dyn Fn`/`dyn FnMut`/`dyn FnOnce` 的调用**：vtable 里放闭包函数（`call`/`call_mut`/`call_once`），`Box<dyn Fn(..)>`、`&dyn Fn(..)` 能直接调用；`Box<dyn FnOnce()>` 按值调用（线程、`Once` 要用）。
- **从 `Box` 里 move 出值**：`*b` 按值读（同 Rust 的 Box 特殊规则）。
- **溢出检查做成 `Assert` 终结符**（同 rustc）：这样溢出的 panic 也跑当前帧的着陆点。drop 胶水也有着陆点（`Drop::drop` panic 时剩下的字段照样 drop）。
- **`main` 返回 `Result`**（`Termination`：`Err` 打印 Debug、退出码 1）；函数项的值是零大小的。
- **线程局部变量**：Rust 的 `thread_local!` 是宏，navi 没有宏，写成属性：`#[thread_local] static NAME: T = init;`，它的类型是 `LocalKey<T>`，用法同 Rust（`NAME.with(|v| ...)`，第一次用时初始化，线程结束时 drop）。实现：编译器把所有 `#[thread_local]` 排成每线程一块的布局，每个线程启动时分配一块，一个 OS 的 TLS 键（`pthread_key`/`TlsAlloc`，线程退出时的析构回调里 drop）指向它；访问是取键再加偏移。

## 2. std2 的内容（E2–E6）

| 步骤 | 内容 |
|---|---|
| E2 核心 | `mem`（`ManuallyDrop`、`MaybeUninit`、`swap`/`replace`/`take`）、`ptr`（`NonNull`、`copy`、`write_bytes`）、`cell`（`Cell`、`RefCell`、`OnceCell`）、`rc`（`Rc`、`Weak`）、`borrow`（`Cow`、`Borrow`）、`pin`（`Pin` 基本部分）、`convert`、`default`、`cmp`、`ops`（区间、`Deref`、`Index`）、`iter`（`Iterator` 及适配器、`IntoIterator`，`for` 循环）、`hash`、`any` 的 `downcast` |
| E3 字符串和格式化 | `String`、`str` 的方法、`char`、`Vec<T>`、切片的方法（排序、二分、`chunks` 等）、`Box<[T]>`/`Box<str>`、`fmt` 全部（`Arguments`、`Write`、宽度精度、各类型的 Display/Debug、`{:#?}`）、数字的解析和格式化（含浮点）、panic 的 payload 是 `String`/`&'static str` |
| E4 集合 | `HashMap`/`HashSet`（SipHash、`RandomState`）、`BTreeMap`/`BTreeSet`、`VecDeque`、`BinaryHeap`；值语义，`Drop`、`Clone`、迭代器、`entry` |
| E5 线程和同步 | OS 线程（`spawn`、`Builder`、`scope`、`park`、`sleep`、`JoinHandle::join` 返回 panic 的 `Err`）、线程局部变量、`sync`（原子类型、`Arc`/`Weak`、`Mutex`/`RwLock`（毒化）、`Condvar`、`Barrier`、`Once`/`OnceLock`/`LazyLock`、`mpsc`）；锁建在 OS 原语上：Linux futex，macOS `os_unfair_lock` 和 `__ulock_wait`，Windows `SRWLOCK`/`WaitOnAddress`（同 Rust）；panic 的状态、`catch_unwind` 的链按线程；`static` 的类型要 `Sync` |
| E6 系统 | `io`（`Read`/`Write`/`BufRead`、`BufReader`/`BufWriter`、`stdin`/`stdout`/`stderr` 带锁和缓冲、`Cursor`）、`fs`、`path`、`env`（参数、环境变量）、`process`（`Command`、`exit`）、`time`（`Instant`、`Duration`、`SystemTime`）、阻塞的 `net`（TCP、UDP） |

## 3. 测试（E7）

- `navi test` 支持所有权语义：测试程序的 harness 用线程并行跑 `#[test]`，每个测试 `catch_unwind`，输出捕获（同现在的语义）。
- `tests/run` 里属于 E 范围的用例按新语义改写，放进 `tests/own/run`（`#[test]` 形式），在 tools/test.sh 里跑；改写时 API 和 Rust 不同的地方顺手记进 spec/std-diff.md。
- 验收：这些用例 5 个平台都过；旧语义照旧（编译器还靠它）。

## 4. 不在 E 里

异步（F）、http/tls/json/regex/log/cli 等（G）、编译器自身的移植（H）。
