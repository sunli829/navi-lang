# navi std 与 Rust std 的差异

navi 的标准库默认照搬 Rust std（模块路径、类型名、trait 名、方法名和签名都相同）。
本文件列出**所有**偏离 Rust 的地方。规则见 [language.md](language.md) 1.14；每增加一处偏离，都要先在这里登记。

## 1. 统一的改写规则

| 规则 | Rust | navi | 原因 |
|---|---|---|---|
| 去掉生命周期 | `fn iter(&self) -> Iter<'_, T>` | `fn iter(&self) -> Iter<T>` | 没有生命周期 |
| 闭包参数 | `F: FnMut(T) -> U`；`FnOnce` | `F: FnMut(T) -> U`（`Fn`、`FnMut` 同 Rust）；Rust 写 `FnOnce` 的地方写 `FnMut`。下列 API 还收函数指针类型 `fn(T) -> U`（带捕获的闭包也能转成它，docs/refactor.md I1）：http 的处理函数、`Url::socket_addrs`。存下闭包的类型不带闭包的类型参数：`LazyLock<T>`（Rust 是 `LazyLock<T, F = fn() -> T>`）、`Distribution::map` 返回的 `DistMap<D, T, U>`（Rust 是 `Map<D, F, T, S>`），闭包放在堆上，经 `dyn FnMut`/`dyn Fn` 调用；`gc::add_cleanup`、`log::Builder::format`、`js::Func::new` 同样 | 没有 `FnOnce`：没有 move，调用闭包不会拿走任何东西；修改了捕获变量的闭包只实现 `FnMut`（通过 `&` 读出的捕获变量是 `&`，同 `&mut` 字段的降级规则） |
| 消费 `self` 的方法 | `into_iter(self)` 会 move | 名字不变，语义变为拷贝或共享 | 没有 move |
| 宏 | `println!`、`panic!`、`assert_eq!`、`format!`、`format_args!` | 普通函数和模板字符串：模板字符串是 `fmt::Arguments`（`format_args!`），`` `...`.to_string() `` 是 `format!` | 没有宏 |

## 2. 不提供的类型和 trait

| Rust | 原因 | navi 中的写法 |
|---|---|---|
| `Box<T>` / `Box<dyn Trait>` | GC 管理内存 | `&mut T` / `&dyn Trait` |
| `Rc<T>`、`Arc<T>`、`rc::Weak`、`sync::Weak` | GC 管理内存 | `&T` / `&mut T`；弱引用是 `std::gc::Weak`（不为打破循环，为缓存：同 Go 的 `weak.Pointer`） |
| `Cell<T>`、`RefCell<T>` | 没有借用检查 | `&mut T` |
| `Cow<T>` | GC 下共享不需要拷贝 | `&T` 或 `String` |
| `Pin<T>` | GC 不移动对象 | 不需要 |
| `ManuallyDrop<T>`、`mem::drop` | 没有 Drop | 不需要 |
| `Copy`、`Send`、`Sync`、`Unpin` | 所有值都能拷贝；不做 auto trait | 不需要（`PhantomData` 有，同 Rust） |
| `Vec::into_boxed_slice` 等和 `Box` 有关的方法 | 没有 `Box` | 无 |

## 3. 依赖 Drop 的 API

| Rust | navi | 说明 |
|---|---|---|
| channel 在所有 `Sender` 被 drop 后关闭 | `Sender::close()` | 新增 API |
| 所有 `Receiver` 被 drop 后，发送方得到 `Disconnected`（`send`、`try_send`、`send_timeout` 失败，阻塞的发送方被叫醒） | `Receiver::close()`（新增 API：丢掉通道里剩下的值）；没调用时，GC 发现没有 `Receiver` 引用了，也同样关闭，只是要等到一次回收（最迟是每 2 分钟一次的强制回收） | 没有 Drop，GC 只能事后发现 |
| `Mutex<T>`、`RwLock<T>` 带数据，`lock()` 返回 guard，drop 时解锁 | 同 Go 的 `sync.Mutex`、`sync.RWMutex`：不带数据，`lock()` / `unlock()`、`try_lock() -> bool`（`RwLock` 另有 `read_lock()` / `read_unlock()`、`try_read_lock()`），由调用者配对（通常用 `defer`）；三者都是句柄（同集合）：拷贝得到的是同一把锁，含锁的结构体可以随意拷贝，`clone()` 得到一把新的、未加锁的锁（同克隆集合得到新集合）；`Condvar::wait(&Mutex)`，`wait_while(&Mutex, F: FnMut() -> bool)`；没有锁中毒、`with_lock`、`get_mut`、`into_inner` | 没有 Drop，guard 无法在作用域结束时释放；数据放在锁旁边，需要改它的方法收 `&mut self`（同 Go，见 spec 1.14 第 5 条） |
| 文件、socket、管道在 drop 时关闭 | `File::close()`、`ChildStdin`/`ChildStdout`/`ChildStderr::close()`，配合 `defer` | 重复调用无害；`Child::wait`/`wait_with_output` 会先关掉仍留在 `Child` 里的 `stdin`（同 Rust），被 `take()` 走的要自己 `close()`，子进程才读到输入结束 |

## 4. 行为差异

| 项目 | Rust | navi |
|---|---|---|
| 集合（`Vec`、`String`、`HashMap` …）的赋值 | move | 拷贝句柄，两者共享同一个容器；要独立副本用 `.clone()` |
| `HashMap::entry`、`BTreeMap::entry` | `Entry` 可变借用 map，用完之前 map 不能改 | `Entry` 不借用 map，记的是表里的位置：用完之前经别的拷贝改了 map（插入、删除），它会指错；没有 `Entry::insert_entry`、`VacantEntry::insert_entry` |
| channel 模块 | 常用 `std::sync::mpsc`（单消费者） | `std::sync::mpmc`（`Receiver` 可以被多个线程共享） |
| 有界 channel 的发送端 | `mpmc::sync_channel` 返回 `Sender` | `sync_channel` 返回 `SyncSender`（同 `mpsc`）：`channel()` 的 `Sender` 从不阻塞，只有它有 `send_timeout`/`send_deadline` 的是 `SyncSender`；编译期能区分会不会阻塞（`docs/effects.md`） |
| `thread::spawn` | 操作系统线程 | 绿色线程（M:N 调度） |
| 定时器通道 | 没有（crossbeam-channel 的 `after`、`tick`；tokio 的 `select!` 加 `sleep`） | `std::time::after(d)`、`tick(d)`、`Ticker`（`stop()`、`reset(d)`），同 Go 1.23 的 `time.After`、`time.Tick`、`time.Ticker`，用在 `select` 里做超时和定时：运行时的定时器通道，不占线程，接收方来取时才产生值，没人引用的被 GC 回收（不必 `stop`），接收方没取走的那拍丢掉 |
| `thread::available_parallelism` | `io::Result<NonZero<usize>>` | `io::Result<usize>`（调度器同时使用的 OS 线程数：`NAVI_MAXPROCS`，否则 CPU 数） |
| —（navi 新增） | — | `thread::cpu_count() -> usize`：CPU 数，不受 `NAVI_MAXPROCS` 影响（同 Go 的 `runtime.NumCPU`） |
| `thread::current()` 等 | `Thread` 有 name、unpark 等；`Builder`、`scope`、`park` | `Thread` 有 `id() -> ThreadId` 和 `name() -> Option<&str>`（主线程是 "main"）；`Builder` 有 `new`、`name`、`stack_size`、`spawn`：`stack_size` 是栈最多能长到多大（栈从小的开始按需增长，同 Go；默认 1 GiB，至少 64 KiB），`spawn` 不会失败（绿色线程不需要 OS 线程），名字出现在 panic 的消息里（`thread 'NAME' panicked at`）；没有 `scope`、`park`/`unpark`，`JoinHandle` 只有 `join` |
| `ThreadId::as_u64` | 不稳定，返回 `NonZero<u64>` | 稳定，返回 `u64`（不为 0） |
| `sync::atomic` | 8 到 64 位的整数、`AtomicBool`、`AtomicPtr`；Ordering 按指定的语义；不能拷贝 | 只有 `AtomicBool`、`AtomicI32`/`U32`/`I64`/`U64`/`Isize`/`Usize`、`AtomicPtr`（没有 8、16 位的），`AtomicBool` 和 32 位的也占一个字；所有操作都是顺序一致的，`Ordering` 参数被忽略，`fence` 什么也不做；原子类型是值（不同于 `Mutex`）：拷贝得到另一个独立的原子变量，线程间共享用 `&` 或 `static`；`AtomicPtr` 只有 `new`、`load`、`store`、`swap`、`compare_exchange`、`into_inner` |
| `Once`、`OnceLock`、`LazyLock`、`Barrier` | 不能拷贝（没有 move 时也只能借用） | 句柄（同 `Mutex`）：拷贝得到的是同一个；`OnceLock` 的 `clone()` 得到一个新的、装着值的克隆的格子；`Once`、`LazyLock`、`Barrier` 没有 `clone()`（同 Rust） |
| 线程里 panic | 只结束该线程，`join()` 返回 `Err` | 相同 |
| panic 的载荷 | `Box<dyn Any + Send>`，通常装着消息 | `std::panic::PanicPayload`：`message()` 和 `location()`；`thread::Result<T> = Result<T, PanicPayload>` |
| `catch_unwind` 的参数 | `F: FnOnce() -> R + UnwindSafe` | `F: FnMut() -> R`（没有 `UnwindSafe`）；被捕获的 panic 仍会先打印消息（同 Rust 的默认 hook） |
| `&T` | 共享借用，保证期间没有人写 | 浅只读：只禁止通过这条路径直接写，不保证别人没在写（见 language.md 1.3） |
| 从 `String` 取得的 `&str`（`as_str()`、`&s[..]`、`trim()` 的结果等） | 借用期间 `String` 不能改 | 是 `String` 缓冲区的视图：之后 `clear()`/`truncate()` 再 `push_str` 会复用这块缓冲区，先前取得的 `&str` 内容跟着变（例如用 `read_line` 的缓冲区做 `HashMap<&str, _>` 的键）；要保存时用 `to_string()` 拷一份。切片落在字符中间时同 Rust panic |

## 5. 暂时的差异（等对应的语言特性实现后消除）

| Rust | navi 现在 | 原因 | 何时消除 |
|---|---|---|---|

## 6. 新增的 API

| API | 说明 |
|---|---|
| `std::io::{print, println, eprint, eprintln}` | 代替 `print!` 系列宏，参数类型 `impl Display` |
| `std::panic::{panic, assert, assert_msg, assert_eq, assert_ne, todo, unimplemented, unreachable}`（都在 prelude 里） | 代替对应的宏，带 `#[track_caller]`；`assert(cond: bool)` 失败时的消息是 `assertion failed: 条件的原文`（同 Rust；由 `#[caller_args]` 传入，spec 1.15），要自定义消息用 navi 新增的 `assert_msg(cond: bool, msg: impl Display)`（Rust 的 `assert!(cond, "...")`）；`todo()`、`unimplemented()`、`unreachable()` 不带参数；没有 `debug_assert!` 系列：只有一种构建模式（spec 1.2），断言一直生效，用 `assert`；`assert_eq<A: PartialEq<B> + Debug, B: Debug>(left: A, right: B)` 和宏一样允许两边类型不同（如 `String` 对 `&str`），参数按值传（没有 move，只是浅拷贝） |
| `Sender::close()` | 见第 3 节 |
| `std::gc` | `collect()`（同 Go 的 `runtime.GC`）、`stats()`、`set_min_heap(bytes)`（M9）、`set_percent(percent)`（同 Go 的 `debug.SetGCPercent`）、`free_os_memory()`（同 Go 的 `debug.FreeOSMemory`）、`set_memory_limit(bytes)`（同 Go 的 `debug.SetMemoryLimit`；环境变量 `NAVI_GC`、`NAVI_MEMLIMIT` 同 `GOGC`、`GOMEMLIMIT`）、`Weak<T>`（同 Go 的 `weak.Pointer`：`new(&T)`、`upgrade()`）、`add_cleanup(&T, F: FnMut(A), A) -> Cleanup`（同 Go 的 `runtime.AddCleanup`）|
| `std::unique` | `Handle<T>`（同 Go 的 `unique` 包：`Handle::new(v)`、`value()`，相等的值同一个句柄；Rust 的 std 没有） |
| `std::bench::Bencher` | `navi bench` 用（Rust 里是不稳定的 `test::Bencher`）：`iter(f)` |
| `std::serde` | 照搬 serde 这个 crate（Rust 的 std 没有）：`Serialize`、`Serializer`、`Deserialize`、`Deserializer`、`Visitor`、`SeqAccess`、`MapAccess`、`EnumAccess` 等，签名去掉生命周期；`#[derive(Serialize, Deserialize)]` 是 std 里的派生宏（`use std::serde::{Serialize, Deserialize}` 同时引入 trait 和宏，同 serde 的 derive 特性），`#[serde(...)]` 支持 rename、rename_all、skip、skip_serializing、skip_deserializing、default、skip_serializing_if、deny_unknown_fields；枚举的四种表示都有：默认的外部标记，`tag`（内部标记）、`tag` + `content`（相邻标记）、`untagged`（反序列化时先读成 `private::Content` 再按标记或逐个变体去试，同 serde） |
| `std::json` | 照 serde_json 这个 crate：`to_string`、`to_string_pretty`、`to_vec`、`to_vec_pretty`、`to_writer`、`to_writer_pretty`、`from_str`、`from_slice`、`from_reader`（`from_reader` 边读边解析，见下），类型要实现 `Serialize` / `Deserialize`（一般用派生），返回 `Result<_, json::Error>`；`json::Serializer<W: io::Write, F: Formatter = CompactFormatter>`（`new`、`pretty`、`with_formatter`、`into_inner`，`&mut Serializer` 实现 serde 的 `Serializer`），`to_writer` 用它：文本先进它自己的缓冲区，攒到约 32 KB 或一个值写完时交给 writer（不先拼成整个字符串；serde_json 是每个记号直接写 writer，慢的 writer 要套 `BufWriter`，这里不用）；`Formatter` 只有 serde_json 里放空白和标点的那几个方法（`begin_array`、`begin_object_key`、`begin_object_value` 等），参数是正在写的 `&mut Vec<u8>`、不返回 `io::Result`，值本身由 `Serializer` 写；`CompactFormatter`、`PrettyFormatter`（`new`、`with_indent`）；读的一侧是 serde_json 的 `Deserializer<R: Read>`（`new`、`from_str`、`from_slice`、`from_reader`、`end`、`into_iter::<T>()`，`&mut Deserializer` 实现 serde 的 `Deserializer`）和 `StreamDeserializer<R, T>`（`new`、`byte_offset`，读一串值，不以 `]`、`}`、`"` 结尾的值后面要有空白或下一个值的开头；出错后迭代结束，serde_json 对切片会从出错处接着读），输入来自 `Read`：`StrRead`、`SliceRead`（先整体检查 UTF-8）、`IoRead`（每次向 reader 要 32 KB，两块缓冲区轮用，跨块的字符串、数字复制到暂存区；内存里只有正在解析的一块，不先读完；字符串逐个检查 UTF-8。serde_json 的 `IoRead` 逐字节读，慢的 reader 要套 `BufReader`；这里不用，但可能读过值的末尾）；这几个类型都在 `json::` 下（serde_json 的 `Read`、`StrRead` 等在 `de::`），`Read` 的方法是公开的（serde_json 的是私有的）；从 `&str`/字节读时不含转义的字符串直接切输入，含转义或跨块的进暂存区，都以 `visit_str` 交给 visitor（navi 没有借用的 `visit_borrowed_str`）；错误带偏移、行、列（`Display` 写偏移，serde_json 写行列）；`json::Value` 表示任意 JSON（对象是按键排序的 `BTreeMap`，`json::Map` 是它的别名）：`Value` 和 `&Value` 实现 `Deserializer`（`from_value` 直接从值读，不经文本，按值时字符串不复制），`to_value` 经 `ValueSerializer`（serde_json 的 `value::Serializer`）直接构造，不经文本；`From` 各整数、浮点（NaN、无穷是 `null`）、`bool`、`String`、`&str`、`Vec<T: Into<Value>>`、`&[T]`、`Option<T>`、`BTreeMap<String, Value>`、`Number`、`()`；`v["k"]`/`v[i]` 缺的是 `null`，`IndexMut` 同 serde_json（`null` 变成空对象，缺的键插入 `null`，越界 panic）；`get`/`get_mut` 收键或下标（`json::Index`，实现给 `&str`、`String`、`&String`、`usize`）；`as_*`、`as_*_mut`、`is_*`、`pointer`、`take`、`FromStr`、`Default`；`Number::as_f64` 同 serde_json 返回 `Option<f64>`（总是 `Some`） |
| `std::hash::hash_one<T: Hash>(v: &T) -> u64` | 用 `DefaultHasher` 哈希一个值（Rust 的 `BuildHasher::hash_one`，navi 没有 `BuildHasher`） |
| `std::js`（只在 js-wasm32 上） | 同 Go 的 syscall/js：`global()`、`Value`（`get`、`set`、`call`、`invoke`、`new` 等）、`Func::new` 让 navi 的闭包能被 JS 调用；调用是同步的，JS 异常变成 panic |
| `Location::args()` | 调用处参数的原文：调用的是带 `#[caller_args]`（spec 1.15）的函数时才有，否则是 `""`。Rust 的 `assert!` 是宏，直接拿到表达式的记号，`Location` 没有这个方法 |
| `include_str(path)`、`include_bytes(path)` | Rust 的 `include_str!`、`include_bytes!`，做成编译器认识的函数（prelude 里）：参数是字符串字面量，路径相对于调用所在的文件；`include_bytes` 返回 `&[u8]`（Rust 是 `&'static [u8; N]`） |
| `std::any::type_name` | 和 Rust 一样，但名字不带模块路径（`Vec<i32>`，Rust 是 `alloc::vec::Vec<i32>`）；`TypeId`、`Any` 不提供 |

## 5. M7 补充标准库时新增的偏离

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| 文件关闭 | `File` drop 时关闭 | `File::close()`；`fs::read`/`fs::write` 等整文件函数自己关闭 | 没有 Drop |
| `io::BufWriter` | drop 时 flush | 必须显式 `flush()` 或 `into_inner()` | 没有 Drop |
| `Path`/`PathBuf` | 基于 `OsStr`，`Path` 是 unsized 类型 | 基于 UTF-8 字符串；`Path` 是持有 `&str` 的普通结构体；`file_name`/`extension`/`file_stem` 返回 `Option<&str>` 而不是 `Option<&OsStr>` | 没有 `OsStr`；unsized 结构体暂不支持 |
| `process::Command` | 直接 fork/exec，可配置 stdin/stdout | POSIX 用 `posix_spawn`（Windows 用 `CreateProcessW`），API 同 Rust（见第 7 节） | — |
| `Vec::drain`、`VecDeque::drain`、`HashMap::drain` | 返回 `Drain<'_, T>` 惰性迭代器 | 立即移走元素，返回 `vec::IntoIter<T>`（`HashMap` 的是 `hash_map::Drain`） | 没有生命周期绑定的借用迭代器 |
| `hash::DefaultHasher` | SipHash-1-3（抗哈希洪水） | FxHash（快，但不抗攻击） | 编译器式负载优先速度 |
| 哈希器的选择 | `HashMap<K, V, S = RandomState>`、`BuildHasher`、`with_hasher`、`BuildHasherDefault` | 没有哈希器类型参数，`HashMap`、`HashSet` 总是用 `DefaultHasher`；没有 `BuildHasher`、`RandomState`、`with_hasher`、`hasher()`；`BuildHasher::hash_one` 是函数 `std::hash::hash_one(&v)` | 简化 |
| `HashMap` 迭代顺序 | 随机种子 | 确定（取决于插入历史） | 便于编译器输出稳定 |
| `f32` 解析 | 精确舍入 | 先精确解析成 `f64` 再转换（极少数情况下有两次舍入） | 简化 |
| `BTreeMap`/`BTreeSet` 的 `range` | `range<T, R: RangeBounds<T>>`（`K: Borrow<T>`） | `range<R: RangeBounds<K>>`（查找方法 `get`、`contains_key`、`remove` 等同 Rust，取 `K: Borrow<Q>` 的 `&Q`） | — |
| `BinaryHeap::peek_mut` | 返回 `PeekMut`，drop 时下沉 | 不提供；用 `pop` 再 `push` | 没有 Drop |
| `BinaryHeap::into_sorted_vec` | 原地排序 | 返回排好序的新 Vec，堆本身不变 | 没有 move：原地排序会破坏仍共享缓冲区的堆 |
| `BinaryHeap::drain` | 返回惰性 `Drain<'_, T>` | 立即取走，返回 `vec::IntoIter<T>` | 同 `Vec::drain` |
| `str::matches` | 返回迭代器 | 迭代器（另有 `matches_count`） | — |

## 7. 补全常用方法时新增的偏离

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| `[T]::copy_from_slice` | `T: Copy`，按位拷贝 | 没有约束，浅拷贝（同赋值）：集合是共享的，要克隆用 `clone_from_slice`；`fill` 同 Rust 克隆 | 没有 `Copy` trait |
| `[T]::concat` / `[T]::join` | `concat<Item>() -> <Self as Concat<Item>>::Output`，`Concat`/`Join` 按 `Borrow` 实现 | `concat<O>() -> O where [T]: Concat<Output = O>`、`join<Sep, O>(sep) -> O where [T]: Join<Sep, Output = O>`；`slice::Concat` 没有 `Item` 参数；实现了 `[S: AsRef<str>]`（得到 `String`）、`[Vec<T>]`、`[&[T]]`、`[[T; N]]`（得到 `Vec<T>`），`join` 的分隔符可以是 `&str`、`&T`、`&[T]` | 历史原因：当时类型位置的 `<X as Trait>::Name` 会让编译器崩溃，也没有 `Borrow`（现在都可以了，接口还没改） |
| `Iterator::cloned` / `copied` / `flatten` 的返回类型 | `Cloned<I>`、`Copied<I>`、`Flatten<I>` | `Cloned<I, T>`、`Copied<I, T>`（`T` 是被引用的类型）、`Flatten<I, U>`（`U` 是 `I::Item`） | 历史原因：当时编译器不支持只经由关联类型约束的 impl 参数（`impl<T, I: Iterator<Item = &T>> Iterator for Cloned<I>`；现在支持，类型还没改） |
| `Iterator::eq`、`ne`、`lt`、`le`、`gt`、`ge`、`cmp`、`partial_cmp` | 有 | 不提供 | 与 `PartialEq`/`PartialOrd`/`Ord` 的同名方法冲突：接收者是还没定类型的整数字面量时（`1.cmp(&2)`）会选中 `Iterator` 的方法 |
| `Iterator::try_fold`、`try_for_each` | 用 `Try` trait | 不提供 | 没有 `Try` trait |
| `Flatten`、`FlatMap`、`StepBy` 的 `DoubleEndedIterator` | 有 | 不提供 | 简化 |
| `[T]::get` | 参数可以是下标或区间 | 只能是下标（`str::get` 只接受区间，同 Rust） | 没有 `SliceIndex` |
| `char` 的分类和大小写映射（`is_alphabetic`、`is_numeric`、`is_uppercase`、`to_uppercase` 等） | 随 Rust 版本更新的 Unicode 版本 | 规则相同（`is_alphabetic` 是 Alphabetic 属性，`is_numeric` 是 Nd、Nl、No，`is_uppercase`/`is_lowercase` 是 Uppercase/Lowercase 属性，大小写映射是简单映射加 SpecialCasing 里无条件的一对多映射，`str::to_lowercase` 词尾的 `Σ` 变成 `ς`），表固定为 Unicode 15.0 | 表来自 Go 的 unicode 包（`std::regex` 共用） |
| `char::is_whitespace` | Unicode White_Space | 相同 | — |
| `f32` 的数学函数 | 调用 `f32` 版本的 libm 函数 | 转成 `f64` 计算再舍入回 `f32` | 简化 |
| `Range`、`RangeInclusive` | `RangeInclusive` 字段私有（`new`、`start()`、`end()`），有 `exhausted` 标志；`contains`、`is_empty`，`RangeBounds::contains` | 字段 `start`、`end` 公开，没有 `new`、`start()`、`end()`，也没有 `exhausted` 标志：取到类型的最大值（反向是最小值）时把另一端退一步表示结束（`0u8..=255` 能迭代完，结束后的 `start`、`end` 和 Rust 不同）；`Range`、`RangeInclusive`、`RangeBounds` 都没有 `contains`、`is_empty` | 结构体由编译器构造，加字段要改编译器 |
| `String::drain` | 惰性迭代器，drop 时移走 | 立即移走文本，返回被移走字符的迭代器 `string::Drain` | 同 `Vec::drain` |
| `ParseIntError`、`ParseFloatError` | `ParseIntError::kind() -> &IntErrorKind`，空串、非法数字、越界的消息不同；`ParseFloatError` 空串另有消息 | 单元结构体（可以写 `Err(ParseIntError)` 比较），没有 `kind`、`IntErrorKind`：所有失败都显示 `invalid digit found in string`（浮点是 `invalid float literal`）；定义在 `std::str`，`std::num` 重新导出 | 简化 |
| `HashSet`、`BTreeSet` | `HashSet` 有 `retain`、`drain`、`take`、`replace`、`reserve`；集合有运算符 `&a \| &b`、`&a & &b`、`&a - &b`、`&a ^ &b` | `HashSet` 没有这些方法；两种集合都没有运算符，用 `union`、`intersection`、`difference`、`symmetric_difference`（惰性迭代器，同 Rust） | 先做常用的 |

## 8. 操作系统层（std::fs / io / env / process）的偏离

std 在私有的 `std::sys` 之上实现这些模块（POSIX：文件描述符、`stat`、`opendir`、`posix_spawn`、`waitpid`；Windows：Win32 句柄和 UTF-16 的 `*W` 函数，如 `FindFirstFileW`、`CreateProcessW`；命令行从 `GetCommandLineW` 按 C 运行时的规则拆分，控制台输出用 `WriteConsoleW`，同 Rust）。

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| `OsStr`/`OsString` | 文件名、环境变量、命令参数用 `OsStr` | 一律 UTF-8 字符串（Windows 上经 UTF-16 的 `*W` 函数，未配对的代理项读成 U+FFFD）：`DirEntry::file_name`、`env::var_os`、`env::vars_os` 返回 `String`；`Command::new/arg/env`、`env::var/set_var` 的参数是 `AsRef<str>`；读到的非 UTF-8 名字按 lossy 转换 | 没有 `OsStr` |
| `io::Error::new(kind, error)` | `error` 是任意 `Into<Box<dyn Error>>`；`io::Error` 不是 `Clone` | `error` 是任意 `Into<&dyn Error>`（任何错误类型、`&str`、`String`）；`get_ref`、`into_inner` 返回 `Option<&dyn Error>`；`std::error::Error` 有 `source()`，没有 `downcast`（没有 `Any`/`TypeId`）；`io::Error` 是 `Clone` | `Box<dyn Error>` 写作 `&dyn Error`（GC 引用） |
| `io::ErrorKind` | `Copy`，`as_str` 私有 | 不是 `Copy`（用 `clone()`）；`as_str()` 公开（即 `Display` 的文字）；`Uncategorized` 公开（Rust 隐藏） | 没有 `Copy` |
| `fs::read_dir` | 惰性读目录，`ReadDir` drop 时关闭 | `read_dir` 调用时一次读完所有项并关闭目录，`ReadDir` 遍历这份列表 | 没有 Drop，惰性读会泄漏目录句柄 |
| `fs::File` | 不可 `Clone`，drop 时关闭 | 拷贝 `File` 是同一个文件的句柄（共享描述符和读写位置），任何一份 `close()` 都关闭它；没有 `try_clone`、`lock`、`&File` 上的 `Read`/`Write` | 没有 Drop |
| `Permissions` | Unix 上是 mode | 相同（`std::os::unix::fs::PermissionsExt`）；Windows 上只有只读属性 | — |
| `io::Stdin` | 全局 `BufReader` 加 `Mutex`，`lock()` 独占 | 全局缓冲区加锁，每次读（`read_line`/`read_until` 是整行）持锁；`StdinLock` 不在两次读之间持锁，多个绿色线程各自拿到完整的读和行，但次序交错 | 没有 Drop 释放锁 |
| `io::Stdout` | 行缓冲，`lock()` 独占 | 行缓冲（同 Rust 的 `LineWriter`，1024 字节）：每次写到最后一个换行为止写出，其余等下一个换行、缓冲区满、`flush()` 或进程退出（`main` 返回、`process::exit`、panic）；`print`/`println` 格式化时持有一把可重入的锁，各线程的行不会交错。`lock()` 返回的 `StdoutLock` 只是转发，不独占（没有 Drop，锁无法在作用域结束时释放）；`StderrLock` 同样只是转发 | 没有 Drop |
| `Cursor<Vec<u8>>` | 拥有这个 Vec | Vec 是引用类型：写入会出现在创建它的那个 Vec 里 | 见第 4 节集合赋值 |
| `Seek::stream_len`、`Read::read_vectored`、`read_buf`、`IoSlice` | 有（部分不稳定） | 没有 | 暂不需要 |
| `env::set_var` / `remove_var` | Rust 2024 起是 `unsafe fn` | 相同（`unsafe fn`）；名字为空或含 `=`、NUL 时 panic | — |
| `env::vars`（Linux） | 读 libc 的 `environ` | 由初始环境（`argv` 之后的 `envp`）里的名字加上之后用 `set_var` 设过的名字，逐个 `getenv` 得到；C 代码直接加进 `environ` 的变量看不到 | navi 的链接器只导入函数，拿不到 `environ` 变量 |
| `env::home_dir` | 没有 `HOME` 时查 `getpwuid_r` | 只看 `HOME`（Windows：`USERPROFILE`） | 简化 |
| `env::split_paths` / `join_paths` | `SplitPaths` 迭代器 / `Result<OsString, _>` | `vec::IntoIter<PathBuf>` / `Result<String, JoinPathsError>` | 没有 `OsString` |
| SIGPIPE | 程序启动时忽略 | 第一次创建管道（`Stdio::piped()`）时才忽略；子进程恢复默认处理 | 运行时不处理信号 |
| `Command` 找程序 | 在子进程的 `PATH` 里找 | 相同：std 自己在子进程环境的 `PATH`（没有就用父进程的）里找，找不到返回 `NotFound`（bionic 的 `posix_spawnp` 只会让子进程以 127 退出） | — |
| `Command::get_args` / `get_envs` | `CommandArgs` / `CommandEnvs` 迭代器 | `slice::Iter<String>` / `slice::Iter<(String, Option<String>)>` | 简化 |
| `Command::output` 同时读 stdout 和 stderr | `poll`（Windows：重叠 I/O） | stderr 在另一个绿色线程里读（Unix 上管道是非阻塞的，等待时只挂起绿色线程，同 Go） | 绿色线程不占 OS 线程 |
| `Child` | 不可 `Clone` | 拷贝共享同一个子进程、管道和 `wait` 得到的状态：一份 wait 过以后，其余的返回同一个状态，`kill` 什么也不做（pid 可能已被复用）；从一份 `take()` 走的管道仍留在其余各份里，但关闭一份即全部关闭 | 没有 Drop |
| 平台扩展 | `std::os::unix`、`std::os::windows`、`std::os::fd` | 有 `std::os::unix::fs`（`symlink`、`PermissionsExt`、`MetadataExt`、`OpenOptionsExt::mode`、`DirBuilderExt::mode`、`FileTypeExt`）、`std::os::unix::process::ExitStatusExt`、`std::os::windows::fs`（`symlink_file`、`symlink_dir`、`MetadataExt`）、`std::os::windows::process::ExitStatusExt`；没有 `std::os::fd`（`AsRawFd` 等） | 先做常用的 |

## 9. 网络（std::net）的偏离

socket 底层都是非阻塞的：会阻塞的操作只挂起当前绿色线程，由运行时的网络轮询器（macOS 用 kqueue，Linux/Android 用 epoll）唤醒，和 Go 一样。

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| 关闭 socket | drop 时关闭 | `TcpListener`、`TcpStream`、`UdpSocket` 提供 `close()`；拷贝共享同一个 socket，任何一份 `close()` 都会关闭它，正阻塞在上面的线程得到错误 | 没有 Drop |
| `try_clone` | `dup` 出新的描述符 | 返回共享同一个 socket（和它的超时、deadline）的拷贝 | 值语义 |
| `TcpListener::incoming` | 迭代器借用监听器 | 迭代器持有监听器的拷贝 | 没有生命周期 |
| 超时 | `SO_RCVTIMEO` / `SO_SNDTIMEO` | 由轮询器计时，超时返回 `ErrorKind::TimedOut`（Rust 在 Unix 上是 `WouldBlock`） | 非阻塞 socket 不用内核超时 |
| deadline（新增） | 没有（只有每次读写各自的 `set_read_timeout`） | 照 Go 的 `SetDeadline`：`TcpStream::set_deadline`、`set_read_deadline`、`set_write_deadline` 收 `Option<Instant>`，是时间点而不是时长：到点后读（写）失败（`TimedOut`），已经在等的也是（Windows 上已经开始的操作用开始时的 deadline），过了点的立即失败，改掉 deadline 后可继续用；和 Rust 的超时并存，取早的那个 | 一段交互（如一个 HTTP 请求）的总时限要用时间点：每次读写重新计时的超时挡不住慢慢来的数据 |
| `net::Conn`（新增） | 没有（Rust 用 `Read + Write` 泛型） | 照 Go 的 `net.Conn`：`Read + Write` 加 `local_addr`、`peer_addr`、三个 deadline 方法和 `close`；`TcpStream`、`TlsStream<C: Conn>` 实现它，http 的客户端和服务端只经它用连接 | 传输层要能换（TLS 套在 TCP 上，还要转发 deadline 和关闭） |
| `net::Dialer`（新增） | 没有（`connect_timeout` 只收一个地址） | 照 Go 的 `net.Dialer`：`timeout`、`deadline`（取早的）、`keepalive`（默认 15 秒，同 Go），`connect` 依次试名字解析出的地址，剩下的时间按 Go 的 `partialDeadline` 分给各个地址（每个至少 2 秒）；名字解析不受时限约束（`getaddrinfo` 是阻塞调用） | Rust 要靠 socket2 |
| `TcpStream::set_keepalive`（新增） | 没有（socket2 有） | `Option<Duration>`：`Some(d)` 打开 TCP keep-alive，空闲 `d` 后开始探测、之后每 `d` 一次（同 Go 的 `SetKeepAlive` 加 `SetKeepAlivePeriod`，取整到秒）；`None` 关掉 | — |
| Windows | 阻塞 socket | 同 Go：重叠 I/O 和完成端口，会阻塞的操作只挂起绿色线程，超时用 `CancelIoEx` 取消；数据经运行时的缓冲（每次读写至多 64KB，每个 socket 的读、写各留一个复用）；`connect` 用 ConnectEx，要先 bind，临时端口不能和 TIME_WAIT 的连接共用；不设 `SO_REUSEADDR` | 绿色线程不占 OS 线程；内核不写绿色线程的栈（栈会移动） |

## 10. 照着常用 crate 做的模块

Go 的标准库里有、Rust 要靠第三方 crate 的功能，navi 放进 std，API 照最常用的 crate，规则同第 1 节（去掉生命周期、`FnOnce` 写 `FnMut`、没有宏）。下面列出和 crate 不同的地方。

### std::url（url crate）

| 项目 | url crate | navi | 原因 |
|---|---|---|---|
| 国际化域名 | 用 IDNA 转成 punycode | 非 ASCII 的主机名返回 `ParseError::IdnaError` | 没有 IDNA 表 |
| `Url::host` | `Option<Host<&str>>` | `Option<Host>`（`Host::Domain(String)`） | 没有默认类型参数 |
| `url[Position::A..Position::B]` | 用 `Position` 区间切片 | `url.slice(Position::A, Position::B)` | 不能用自定义类型的区间做 `Index` |
| `query_pairs_mut()` | 返回的 `Serializer` drop 时写回 URL | 每次 `append_pair` 等调用后立即写回 URL；`finish()` 返回查询串 | 没有 Drop |
| `query_pairs()` | 迭代 `(Cow<str>, Cow<str>)` | 迭代 `(String, String)` | 没有 `Cow` |
| `socket_addrs` | 参数是 `impl Fn() -> Option<u16>` | 参数是 `fn() -> Option<u16>` | 还没改成泛型（docs/refactor.md I1） |
| `percent_encoding::AsciiSet` | `&'static AsciiSet` 常量 | 常量和参数是值（`NON_ALPHANUMERIC`、`CONTROLS`）；`add`/`remove`/`union`/`complement` 同样是 `const fn` | 集合只有 16 字节 |
| `make_relative`、`from_file_path`、`to_file_path` | 有 | 没有 | 暂不需要 |

### std::http（类型照 http crate，客户端照 reqwest::blocking，路由照 Go 的 ServeMux）

| 项目 | 参考 | navi | 原因 |
|---|---|---|---|
| TLS | reqwest 用 native-tls 或 rustls，支持 TLS 1.2 和 1.3 | https 走 `std::tls`（TLS 1.3 和 1.2）；`ClientBuilder::add_root_certificate`、`tls_built_in_root_certs`、`danger_accept_invalid_certs`、`danger_accept_invalid_hostnames` 同 reqwest；证书类型是 `crypto::x509::Certificate`（`http::Certificate`） | — |
| `HeaderMap` | 键是 `HeaderName`，值是 `HeaderValue` | 键和值都是字符串：`get` 返回 `Option<&str>`，`get_all` 返回 `Vec<&str>`；名字不区分大小写，存成小写，按插入顺序保留多个值 | 简化 |
| `Request<T>` / `Response<T>` | 泛型 body | 不带类型参数，body 是 `Body`（字节或 `&mut dyn Read`）；收到的消息的 body 从连接上读 | 简化 |
| `Method` | `Method::GET` 等常量 | 相同；不是 `Copy`（值类型，赋值即拷贝） | 没有 `Copy` |
| 读取响应 | reqwest `text()` / `bytes()` / `json()` | 相同（按值接收）；`json::<T>()` 用 `std::json` | — |
| 构造响应（服务端） | tiny_http `Response::from_string` 等 | `Response::from_string`、`from_html`、`from_json(&x)`、`from_body`、`error(status, msg)`（同 Go 的 `http.Error`）、`redirect`；链式修改用 `with_status`、`with_header`、`with_body` | `text`/`json` 已经是读取方法 |
| 连接复用 | 响应 drop 时归还连接 | 响应体读到结尾时归还；没读完的响应占着它的连接，下一个请求开新连接 | 没有 Drop |
| `http::get` / `http::post` | reqwest `blocking::get` 每次新建 `Client` | 共用一个默认 `Client`（同 Go 的 `DefaultClient`），连接复用 | 每次新建会留下打开的连接 |
| 空闲连接 | `Client` drop 时关闭；`pool_idle_timeout` 默认 90 秒 | `pool_idle_timeout` 相同（下次取用或归还连接时关掉超时的）；另有 `Client::close_idle_connections()`（同 Go） | 没有 Drop |
| 复用的连接上请求失败 | 重发（hyper：请求未写出时） | 只重发可重放的请求：幂等方法（GET、HEAD、OPTIONS、TRACE、PUT、DELETE）或带 `Idempotency-Key`，且 body 可以再发（同 Go 的 `shouldRetryRequest`）；超时不重发 | POST 可能已被服务端处理 |
| 客户端超时 | reqwest `timeout` 是整个请求的时限（从开始连接到响应体读完） | 相同（同 Go 的 `Client.Timeout`）：连接、TLS 握手、发请求、等响应头、读响应体共用一个时间点，跟随的重定向也算在内，HTTP/1.1 和 HTTP/2 一样；超时后 HTTP/1.1 关掉连接，HTTP/2 只重置这个流。`RequestBuilder::timeout` 同 reqwest，替换客户端的。`connect_timeout` 同 reqwest，管 TCP 连接（名字的所有地址，同 `net::Dialer`）和 TLS 握手 | — |
| TCP keep-alive | reqwest `tcp_keepalive(Option<Duration>)` | 同名；默认每 30 秒（同 Go 的 `DefaultTransport`） | — |
| 服务端超时 | Go `ReadTimeout`、`WriteTimeout`、`IdleTimeout` | `Server::read_timeout` 同 Go 的 `ReadTimeout`：从请求开始（连接上后面的请求从它的第一行起）读完头和 body 的时限，是 deadline，慢慢发不会延长；`write_timeout` 同 `WriteTimeout`：从读完请求头到写完响应（处理函数的时间也算）；两者也管 TLS 握手；`idle_timeout` 同 Go；读请求超时直接断开，不回应答（同 Go）；不管 HTTP/2 的流 | — |
| 服务端 | Go `http.Handler` 接口 | 处理函数是 `fn(&mut Request) -> Response`；每个连接一个绿色线程；`Router::handle` 自己也是这种函数，用闭包 `\|req\| r.handle(req)` 传给 `Server::serve` | 还没改成泛型（docs/refactor.md I1） |
| 处理函数 panic | Go 的服务器恢复 panic，只断开这个连接 | 相同（打印 panic 的消息；HTTP/2 只重置这个流，同 Go 的 `INTERNAL_ERROR`） | — |
| `Content-Type` | Go 用 `DetectContentType` 嗅探 | 有 body 又没设时一律 `text/plain; charset=utf-8` | 简化 |
| 未读完的请求体 | Go 读掉最多 256 KiB 后复用连接 | 相同 | — |
| 路由 | Go 1.22 `ServeMux` 模式 | 支持 `[METHOD ][HOST]/path`、`{name}`、`{name...}`、`{$}`、末尾 `/` 的子树、404/405（带 `Allow`）、子树根补斜杠的 301；不做路径清理（`//`、`..`）的重定向；冲突检查只查完全相同的模式 | 简化 |
| HTTP/2 | reqwest 和 Go 都自动协商 | 同 Go：TLS 上 ALPN 选 h2；明文要服务端 `Protocols::set_unencrypted_http2(true)`（Go 1.24 的 `http.Protocols`）、客户端 `http2_prior_knowledge()`（reqwest 的名字）；`http1_only()` 关掉；不做服务端推送、优先级、trailers（收到的丢掉）、`Upgrade: h2c`（RFC 9113 已删） | — |
| 代理、Cookie jar、压缩 | reqwest 有 | 没有 | 暂不需要 |

### std::tls（API 照 native-tls crate，实现照 Go 的 crypto/tls）

| 项目 | native-tls | navi | 原因 |
|---|---|---|---|
| 实现 | 调系统的 TLS 库（OpenSSL、Secure Transport、SChannel） | 纯 navi 实现（同 Go），证书验证用 `crypto::x509`（macOS、Windows 上是系统的验证器） | 用户选择照 Go 自己实现 |
| 版本 | 系统支持的都行 | TLS 1.3 和 1.2 的客户端和服务端（同 Go 的默认）：1.2 是 ECDHE 加 AES-GCM、ChaCha20-Poly1305 或 AES-CBC-SHA；不支持重协商，不支持 1.1 及更早 | 同 Go |
| `connect` | 返回 `Result<TlsStream<S>, HandshakeError<S>>`（可能 `WouldBlock`） | 返回 `Result<TlsStream<S>, Error>`；流都是阻塞的 | 没有非阻塞流 |
| `Certificate` | `native_tls::Certificate` | 就是 `crypto::x509::Certificate` | 不需要两个类型 |
| `Identity`、`TlsAcceptor` | `Identity::from_pkcs8`、`from_pkcs12` | `Identity::from_pkcs8`（私钥也可以是 PKCS#1、SEC 1 的 PEM）、`from_parts`；没有 PKCS#12；`TlsAcceptorBuilder::alpn_protocols` 是新增的（同 Go 的 NextProtos） | 不需要 PKCS#12 |
| 客户端证书 | `TlsConnectorBuilder::identity`；服务端没有 | 客户端同 native-tls；服务端照 Go：`TlsAcceptorBuilder::client_auth(ClientAuth::…)`（Go 的五种 ClientAuthType）和 `add_client_ca`，`TlsStream::peer_certificate` 取客户端证书 | native-tls 服务端不支持 |
| 会话恢复、0-RTT | 有（由平台决定） | 同 Go：服务端默认发 ticket（会话状态用每个 `TlsAcceptor` 随机的密钥 AES-GCM 加密，7 天有效，带客户端证书）；客户端默认不缓存，`TlsConnectorBuilder::session_cache(n)` 开启（Go 的 ClientSessionCache，按服务器名的 LRU，同一个 connector 的克隆共享）；`TlsStream::did_resume()`（Go 的 DidResume）。TLS 1.3 用 PSK 加 (EC)DHE，TLS 1.2 用 RFC 5077 的 session ticket（客户端只在开了缓存时发这个扩展）；没有 0-RTT，也没有 TLS 1.2 的会话 ID 缓存（同 Go） | 0-RTT 不做（同 Go 的默认） |
| 没有 close_notify 就断开 | 视实现而定 | 记录边界上的断开当作数据结束（同 Go） | 很多服务器这样关连接 |
| `net::Conn` | 没有 | 同 Go 的 `tls.Conn` 是 `net.Conn`：`TlsStream<C: net::Conn>` 实现 `net::Conn`，地址和 deadline 是底下连接的；`close()` 先发 close_notify（给 5 秒），再关底下的连接，有写正在等时不发（同 Go 的 `Conn.Close`）；记录之间的读超时可以重试，记录中间的读超时和写超时之后流不再可用（同 Go） | 没有 Drop，要能关掉底下的连接 |

### std::regex（regex crate）

语法和语义同 regex crate（RE2：不支持反向引用和环视，匹配时间与输入长度成线性）。Unicode 表来自 Go 的 unicode 包（Unicode 15.0），由 `tools/genregex` 生成。

| 项目 | regex crate | navi | 原因 |
|---|---|---|---|
| 用闭包计算替换文本 | `replace_all(text, \|caps\| ...)`（`Replacer` 对 `FnMut` 实现） | `replace_all_with(text, \|caps\| ...)`（还有 `replace_with`、`replacen_with`）；`Replacer` 只对 `&str`、`String`、`&String`、`NoExpand` 实现 | 对闭包的通用 impl 会和 `&str` 等的重叠（同 `str` 的模式） |
| `replace` 等的返回值 | `Cow<str>` | `String` | 没有 `Cow` |
| `&caps[i]`、`&caps["name"]` | `Index`，组不存在时 panic | `caps.at(i)`（组没参与匹配时是 `""`）；按名字用 `caps.name("n")` | 不能对返回 `str` 的 `Index` 做重载 |
| `Match::range` | `Range<usize>` | 相同 | — |
| `regex::bytes`、`Regex::captures_read`、`CaptureLocations`、`RegexSet` 的 `matches_read_at` | 有 | 没有 | 暂不需要 |
| `\p{..}` | 全部 Unicode 属性 | 一般类别、文字（script）和 `Alphabetic`、`White_Space`、`Lowercase`、`Uppercase` 等少数属性 | 表的大小 |
| 大小写折叠 | 简单折叠（simple case folding） | 相同 | — |
| 性能 | 惰性 DFA、字面量优化 | 字面量前缀和首字节跳跃，之后是 Pike VM（求分组时短匹配用有界回溯）；没有 DFA，Pike VM 路径比 Go 的 regexp 慢一个数量级（navi 还不做内联） | 先保证正确 |

### std::rand（rand crate 0.9）

同一个种子得到的值和 rand 0.9 相同（`StdRng` 是 ChaCha12，`SmallRng` 是 Xoshiro256++；`random_range`、`Uniform`、`shuffle`、`choose`、`WeightedIndex` 等的抽取方式都照 0.9），已经用 crate 核对过。0.8 的名字（`thread_rng`、`gen`、`gen_range`、`gen_bool`）保留为别名。

| 项目 | rand | navi | 原因 |
|---|---|---|---|
| `rand::rng()`（`ThreadRng`） | 每个线程一个生成器 | 每个 OS 线程一个 ChaCha12（同 Go 的 fastrand），绿色线程用它所在的 OS 线程的；每 64 KiB 输出从操作系统重新取种子 | 绿色线程很多，每个一个生成器不划算 |
| `OsRng` 的来源 | `getrandom` crate | macOS `getentropy`；Linux/Android `getrandom` 系统调用（不可用时读 `/dev/urandom`）；Windows `rand_s` | — |
| `StandardUniform` 的元组 | 最多 12 个元素 | 最多 6 个 | 先做常用的 |
| `IteratorRandom::choose`、`choose_multiple`，`IndexedRandom::choose_multiple` | 有 | 有，分布相同，但抽取顺序和 crate 不同（同一个种子的结果不同） | 简化 |
| `WeightedIndex::new` | 参数是元素可 `Borrow<X>` 的迭代器 | 元素就是 `X` 的迭代器（传数组或 `Vec`，不能传 `&[X]`） | 历史原因：当时没有 `Borrow` |
| `Distribution::map` | `F: Fn(T) -> S`，返回 `Map<D, F, T, S>` | `F: Fn(T) -> U`，返回 `DistMap<D, T, U>`（闭包放在堆上） | 返回类型里不带闭包的类型 |
| `rand::distr` 的其他分布（`Slice`、`WeightedAliasIndex`、rand_distr 里的正态分布等） | 有 | 没有 | 暂不需要 |

### std::chrono（chrono crate 0.4）

格式化、解析、RFC 3339/2822、日历和 `TimeDelta` 的结果和 chrono 0.4.44 相同（用同一个程序对比过，包括 `TZ` 设为几个不同时区时的 `Local`）。

| 项目 | chrono | navi | 原因 |
|---|---|---|---|
| `Local` | 读 tz 数据库（Unix）或 Win32 API | 用 C 库的 `localtime_r`（Windows：`_localtime64_s`），同样遵守 `TZ` | 不自带时区数据库 |
| `Local` 的 `Ambiguous` | 文档说是 `(earliest, latest)`，0.4.44 在 Unix 上实际按偏移量从小到大排（较晚的在前） | 按文档：较早的在前 | 照文档的语义 |
| `Copy` | `NaiveDate`、`DateTime` 等是 `Copy` | 值类型，赋值就是拷贝 | 没有 `Copy` |
| `format` 的返回值 | `DelayedFormat<StrftimeItems>` | `DelayedFormat`（不带类型参数）；格式串在显示时解析，不合法时 `to_string` panic（同 chrono） | 简化 |
| `StrftimeItems`、`Parsed` 的逐字段 setter、`format::Locale`、`serde` 支持、`chrono-tz` | 有 | 没有（`Parsed` 只有 `to_*` 方法） | 暂不需要 |
| `NaiveDate::from_ymd` 等会 panic 的旧接口（0.4 已弃用） | 有 | 只有 `_opt` 版本 | 照新接口 |

### std::base64、std::hex、std::crypto、std::hash::{crc32, adler32}

API 照 base64 0.22（`Engine`）、hex、RustCrypto（`Digest`、`Mac`、`Hmac<D>`）、crc32fast 和 adler32 crate。

| 项目 | crate | navi | 原因 |
|---|---|---|---|
| `Digest::finalize` | 返回定长的 `GenericArray` | 返回 `Vec<u8>` | 没有 const 泛型数组输出 |
| `Hmac<D>` | `Hmac<Sha256>` 等 | 相同；`Mac` trait 的 `finalize` 返回 `Vec<u8>`（crate 是 `CtOutput`，比较时恒定时间），比较请用 `verify_slice` 或 `crypto::subtle::constant_time_eq` | 简化 |
| 哈希器写入 | `Digest::update`、`io::Write` | 相同（都实现 `io::Write`，可以 `io::copy` 进去） | — |
| base64 的引擎 | `GeneralPurpose`、`GeneralPurposeConfig`、`alphabet`、`read`/`write` 包装器 | 同 base64：`engine::GeneralPurpose::new(&alphabet, config)`、`general_purpose` 里的预设引擎和配置、`alphabet` 的预设字母表和 `Alphabet::new`；没有 `read`/`write` 包装器（`EncoderWriter`、`DecoderReader`） | 暂不需要 |
| crc32 的 `Hasher::new_with_initial` | 有 | 有；没有 SIMD 加速 | — |
| AEAD（`aead`、`aes`、`aes-gcm`、`chacha20poly1305`、`hkdf` crate） | 密钥、nonce、标签是定长数组（`GenericArray`），`encrypt_in_place_detached` 返回 `Tag` | `crypto::aead`、`crypto::aes`、`crypto::aes_gcm`、`crypto::chacha20poly1305`、`crypto::hkdf`，用 `&[u8]`，长度不对返回错误；`encrypt_in_place_detached` 返回 `Vec<u8>` 的标签 | 没有定长数组输出 |
| SHA-256 的实现 | sha2 crate 有 CPU 指令时用指令 | 相同：arm64 的 SHA2 指令、x86 的 SHA 扩展（`.s` 汇编，同 Go）；M4 上约 2.8 GB/s（软件约 0.16 GB/s）；`NAVI_DEBUG=noaes` 也让它走软件 | — |
| AES、AES-GCM 的实现 | 有 CPU 指令时用指令，否则软件 | 相同：arm64 的 AES/PMULL、x86 的 AES-NI/PCLMULQDQ 用 `.s` 汇编（docs/asm.md），计数器模式和 GHASH 都在汇编里；两种架构上都同 Go 一遍完成（八块一组：计数器模式八块交错过各轮，GHASH 用 H 到 H^8 合并八块、只约简一次，和下一组的 AES 交错在同一个循环里），M4 上 AES-128-GCM 约 9.4 GB/s（同 Go）；软件路径的 GHASH 是恒定时间的（BearSSL ctmul64），AES 查表；`NAVI_DEBUG=noaes` 强制走软件 | — |
| ChaCha20-Poly1305 | 有 SIMD 汇编 | 同 Go：arm64 上 ChaCha20 用 NEON 一次算四块（照 Go 的 chacha_arm64.s），amd64 上用 SSE2 一次一块；Poly1305 用 64 位分量（照 Go），两个架构上的分块循环是汇编；其他架构是纯软件。M4 上约 1.3 GB/s（Go 1.25 GB/s） | |
| X25519（`x25519-dalek`） | `StaticSecret`、`PublicKey`、`SharedSecret`、`x25519` | `crypto::x25519`，相同；恒定时间（51 位分肢，蒙哥马利阶梯） | — |
| Ed25519（`ed25519-dalek`） | `SigningKey`、`VerifyingKey`、`Signature`，`sign`、`verify`（`Signer`/`Verifier` trait） | `crypto::ed25519`：同名类型，`sign`、`verify` 是固有方法（没有 `signature` crate 的 trait）；验签照 Go 的 crypto/ed25519（S 必须小于 L，接受非规范的 A、R 编码），`verify_strict` 同 `verify`；没有 Ed25519ph/ctx。M4 上签名约 38 µs、验签约 59 µs（Go 14 / 28 µs） | 先求正确，再追速度 |
| P-256、P-384（`p256`、`p384` crate） | `ecdsa::{VerifyingKey, SigningKey, Signature}`、`ecdh` | `crypto::p256`、`crypto::p384`：签名和验签（`SigningKey`、`VerifyingKey`、DER 或定长的 `Signature`，签名的 nonce 用系统随机数）和 ECDH（`ecdh::{EphemeralSecret, PublicKey, SharedSecret}`）；每条曲线由 `tools/gennistec.py` 生成专用代码（同 Go 的 nistec：定长数组的域和标量运算；点用 Go 的 P-256 汇编里的 Jacobian 公式，带符号 5 位窗口常数时间查表，基点用仿射倍数表加混合加法），P-256 的域运算和查表在 arm64、amd64 上是汇编（同 Go，`tools/genp256asm.py` 生成），M4 上 P-256 ECDH 约 44 µs、签名约 21 µs、验签约 61 µs，P-384 验签约 0.3 ms（Go 27 / 16 / 36 µs、0.33 ms）| TLS 客户端只需要验签和密钥交换 |
| RSA（`rsa` crate） | `RsaPublicKey`、`RsaPrivateKey`，`verify` / `sign`（`Pkcs1v15Sign`、`Pss`），加解密 | `crypto::rsa`：验签和签名（`RsaPrivateKey::from_pkcs1_der` / `from_pkcs8_der`，私钥运算是恒定时间的定长窗口，有 PKCS#1 的 CRT 值时用 CRT；蒙哥马利乘法照 Go 的 bigmod，核心的 z += x·y 在 arm64、amd64 上是汇编，原地计算不分配；M4 上 2048 位签名约 1.0 ms、验签约 31 µs，Go 约 0.73 ms、22 µs），没有加解密；`Pss::new_with_any_salt` 同 Go 的 `PSSSaltLengthAuto` | TLS 只需要签名和验签 |
| PEM（`pem` crate） | `parse`、`parse_many`、`encode`、`Pem` | `std::pem`，相同；不保留 RFC 1421 的头部（读的时候跳过） | 用不到 |
| X.509（Go 的 crypto/x509；Rust 没有对应的常用 crate） | `Certificate`、`CertPool`、`VerifyOptions`、`Verify`、`VerifyHostname`、`SystemCertPool` | `crypto::x509`：解析（`Certificate::from_der` / `from_pem`）和验证链，行为和错误信息与 Go 1.26 一致（40 个用例逐字对照）；字段改成方法，时间是 Unix 秒；签名支持 RSA（PKCS#1 v1.5、PSS）、ECDSA P-256/P-384 和 Ed25519（公钥、PKCS#8 私钥照 RFC 8410）；不检查证书策略；名称约束只检查 DNS 名和 IP，带邮箱或 URI 约束且证书有这类名字时验证失败；系统根证书同 Go：macOS 用 Security.framework 的 SecTrustEvaluateWithError，Windows 用 CryptoAPI 的 CertGetCertificateChain（这两个平台的吊销检查和策略由系统做），其他平台读 CA 文件，不做吊销检查。`crypto::der` 是读 DER 的游标（同 Go 的 cryptobyte） | 只做 TLS 客户端需要的部分 |

### std::compress（flate2 crate）

DEFLATE、zlib、gzip 都是 std 自己实现的（没有用 miniz 或 zlib）：编码是哈希链 LZ77（4 级以上惰性匹配）加动态 Huffman，压缩率和 zlib 相当；解码支持全部块类型。已经和 Python 的 zlib/gzip、系统的 gzip 互相验证过。

| 项目 | flate2 | navi | 原因 |
|---|---|---|---|
| 写入方向的编码器结束 | drop 时写完结尾 | 必须调用 `finish()`（返回内部的 writer）或 `try_finish()` | 没有 Drop |
| `write::*Decoder` | 边写边解压 | 写入的数据先缓存，`try_finish`/`finish` 时一次解压写出 | 解码器是"拉"输入的 |
| `bufread::*`、`Decompress`/`Compress` 底层接口、`GzHeader` 的 `mtime_as_datetime`、zlib 预设字典 | 有 | 没有 | 暂不需要 |
| 写入编码器的 `flush` | 同步刷新（sync flush） | 相同 | — |
| 性能 | miniz/zlib（C） | 约为 C 实现的十分之一到二十分之一（navi 还不内联） | — |

### std::log（log crate 加 env_logger）

| 项目 | log / env_logger | navi | 原因 |
|---|---|---|---|
| `error!`、`info!` 等 | 宏；级别关闭时参数不求值 | 函数 `log::error(msg)` 等，参数是 `impl Display`；模板字符串是惰性的 `fmt::Arguments`，级别关闭时不格式化，但 `${}` 里的表达式照常求值 | 没有宏 |
| 指定 target | `info!(target: "net", ...)` | `log::log_target("net", Level::Info, msg)` | 没有宏 |
| 默认 target | 模块路径 `module_path!()` | 相同：调用处的模块路径（日志函数是 `#[track_caller]`，编译器把模块路径记在调用位置里） | 没有宏 |
| `set_logger` | 参数是 `&'static dyn Log` | `&dyn Log`（GC 引用） | 没有生命周期 |
| 环境变量 | `RUST_LOG` | `NAVI_LOG`（语法相同：`info`、`net=debug,warn`） | — |
| `Target::Pipe` | `Box<dyn Write + Send>` | `&mut dyn Write` | 没有 `Box` |
| 颜色、`WriteStyle` | 有 | 接受但不输出颜色 | 简化 |
| `kv`（结构化字段）、`log::Log` 的 `&'static` 全局记录器以外的用法 | 有 | 没有 | 暂不需要 |

### std::build（navi 新增：构建信息）

| 项目 | Rust / Go | navi | 原因 |
|---|---|---|---|
| 包的元数据 | `env!("CARGO_PKG_NAME")`、`env!("CARGO_PKG_VERSION")`、`env!("CARGO_PKG_DESCRIPTION")`、`env!("CARGO_PKG_AUTHORS")`（以 `:` 连接）、`LICENSE`、`REPOSITORY`、`HOMEPAGE` | `std::build::package_name()`、`package_version()`、`package_description()`、`package_authors()`（以 `, ` 连接）、`package_license()`、`package_repository()`、`package_homepage()`，编译时就是常量，来自调用所在 crate 的 `navi.toml` | 没有宏；函数比环境变量名直接 |
| 构建时从外面传值 | Rust：`option_env!("X")` 读环境变量；Go：`-ldflags "-X main.x=..."` | `navi build --var x=...`，`std::build::var("x") -> Option<&str>`（名字是字面量） | 构建依赖什么写在命令行上，不悄悄依赖环境；源码里出现 `std::build` 的 crate 才把 `--var` 算进缓存的键 |

### std::cli（clap 4 的 builder API 和 derive）

帮助、版本和错误的文本（包括相似参数提示、`--` 提示、错误里的用法行）和 clap 4.6 逐字相同，已经用同样的程序对比过。

| 项目 | clap | navi | 原因 |
|---|---|---|---|
| derive API | `#[derive(Parser, Args, Subcommand, ValueEnum)]` | 相同（`std::cli` 里的派生宏，生成 builder 代码）：字段类型决定行为（`bool` 开关、`Option` 可省、`Vec` 多个、其余必填）、`///` 注释作帮助、`#[command(...)]`、`#[arg(...)]`、`#[value(name)]`；`#[command(version)]`、`#[command(about)]`、`#[command(author)]` 不写值时取包的（`std::build`，同 clap 从 Cargo 取），没写 `name` 时用包名；`ValueEnum` 同时生成 `FromStr` 和 `Display`（`get_one` 用 `FromStr` 取值）；每个取值的字段按其类型生成解析器 `ValueParser::of::<T>()`（同 clap 的 `value_parser!(T)`，不看类型名的文字），解析命令行时就报 `FromStr` 的错误 | — |
| `value_parser!(T)`、`value_parser!(u16).range(..)`、`["a", "b"]` | 宏和多种 `IntoResettable` | `ValueParser::of::<T>()`（或函数 `value_parser::<T>()`，`T: FromStr`，`T::Err: Display`；解析失败的消息是 `FromStr` 的错误，8/16/32 位整数同 clap 报 `300 is not in 0..=255`）、`i64_range(lo, hi)`、`u64_range`、`possible(&[..])`、`i64()`、`u64()`、`f64()`、`bool()`、`string()` | 没有宏 |
| `get_one::<T>` | 返回 `Option<&T>`，值在解析时按 value_parser 转换；类型不符时 panic | 返回 `Option<T>`：解析命令行时 value_parser 已检查过值（包括环境变量和默认值），取值时用 `T` 的 `FromStr` 从字符串转换；转换不了即定义与取值不符，panic（`try_get_one` 返回错误） | 没有 `Any`，不能存类型擦除的值；GC 语言里返回拷贝即可 |
| `get_many::<T>` | `ValuesRef<T>` | `vec::IntoIter<T>` | 同上 |
| builder 方法 | 消费 `self` | `&mut self`，返回 `&mut Self`（同 `std::process::Command`）；`Command::arg`/`subcommand` 接受 `impl Into<Arg>`/`impl Into<Command>`，链式调用的结果（`&mut Arg`）直接加入，`&Arg` 加入其克隆；`Args::augment_args` 等 trait 方法仍按值传 `Command` | 没有 move：按值的 `self` 每次调用都复制整个 `Command`（原来 100 个参数的命令构建一次约 1.7 ms，平方级） |
| 颜色、自动换行到终端宽度、`long_help` 与 `help` 两种格式 | 有 | 不输出颜色、不按宽度换行；`render_long_help` 同 `render_help` | 简化 |
| 负数作为值（`allow_negative_numbers`）、`ArgGroup`、`Command::mut_arg`、补全脚本 | 有 | 没有 | 暂不需要 |

### std::csv（csv crate）

读写的结果和错误信息与 csv 1.4 相同（用同一个程序对比过），下面几处除外。

| 项目 | csv crate | navi | 原因 |
|---|---|---|---|
| `Position` 的 `line`、`byte` | 由 csv-core 的状态机得出：`\r\n` 的 `\n` 算在下一条记录的开头，引号字段里的换行不计行数 | 记录第一个字节的偏移和它所在的行 | 照记录的真实位置 |
| `deserialize`、`serialize` | serde | 通过 `std::serde`，和 csv crate 相同：结构体按表头名对应字段（没有表头时按位置），元组、数组、`Vec` 按位置；`Option` 字段空字符串是 `None` | 相同 |
| `headers()` | 返回 `&StringRecord` | 返回 `StringRecord`（拷贝） | 简化 |
| 写入 | `Writer` drop 时刷新缓冲 | 必须 `flush()` 或 `into_inner()` | 没有 Drop |
| `write_record` 结束只用 `write_field` 写出的记录 | `write_record(None::<&[u8]>)` | 传一个空迭代器（如空 `Vec`） | 写法差异 |
| `StringRecord` 的 `Index`（`&rec[0]`）、`Reader::seek`、`csv::invalid_option` 等 | 有 | 用 `get(i)`；其余没有 | 暂不需要 |
