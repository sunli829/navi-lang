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

## 进度

- E1 已完成（2026-12-08），线程局部变量挪到 E5 和线程一起做。模板字符串是 `fmt::Arguments<'a>`（`mir/closure.navi` 的 `own_template`：洞的值求值到语句级临时值，`Piece::Arg` 存它的指针和 `fmt::rt::arg_<trait>::<T>`）；std2 的 fmt 改成 Rust 的形状（`Write`、`Formatter<'a>` 带宽度精度对齐、`pad`/`pad_integral`、各格式化 trait、`debug_*`）。`dyn Fn`/`dyn FnMut` 经 vtable 调用（std2 的 `Fn::call`/`FnMut::call_mut`，实参打包成元组，闭包的 shim 拆开），`Box<dyn Fn>` 经自动解引用调用；trait 方法只在 Self 的关联类型里提到 Self 时可以经 dyn 调用；vtable 解析方法时带上 trait 的实参。`*b` 按值从 `Box` 里 move 出值（`boxed::into_inner`）。可能 panic 的语句（溢出检查、除法）单独结尾一块，也有着陆点；drop 胶水有着陆点（结构体和元组：`Drop::drop` 或字段的胶水 panic 时剩下的字段照样 drop）。`main` 可以返回 `Result`（`process::Termination`、`ExitCode`；入口调 `rt::lang_start::<T>(main)`）。NLL 允许 `&mut (dyn T + 'a)` 缩短对象生存期。修了：所有权语义的 vtable 前留一个字（merge 把 dyn 槽后面那个字也算作槽，后一个 vtable 的 drop 胶水被当成方法丢掉）。还没做：函数项的值是零大小的。
- E2 已完成（2026-12-08）。iter（`Iterator` 和常用适配器、`DoubleEndedIterator`、`ExactSizeIterator`、`IntoIterator`、`FromIterator`、`Extend`、`Sum`/`Product`、`Step` 和区间的迭代、`empty`/`once`/`repeat`/`from_fn`/`successors`）、ops 的区间（`RangeInclusive` 照 Rust 带 `exhausted`，编译器构造时补 `false`；`Bound`、`RangeBounds`）、切片迭代器、cmp 的 `lt`/`le`/`gt`/`ge` 和 `Ord::max`/`min`/`clamp`、`Reverse`、`default`、`convert`、`Option`/`Result` 的常用方法、`cell`（`UnsafeCell`、`Cell`、`RefCell`、`OnceCell`）、`rc`（`Rc`、`Weak`）、`mem`（`ManuallyDrop`：lang item，不 drop 内容；`MaybeUninit`、`take`、`zeroed`）、`ptr`（`NonNull`、`copy`、`write_bytes`、`eq`）、`hash`（`Hash`、`Hasher`、`BuildHasher`、SipHash-1-3 的 `DefaultHasher`）、`borrow`、`any` 的 `downcast_ref`/`downcast_mut`、`pin`。编译器：位置表达式做被调用的值时就地调用（`(self.f)(x)` 不复制出来）；经原始指针的借用不登记（rustc 的 ignore_borrow）；match 分支整个模式匹配成功后才绑定；实例里复制的闭包按实例的类型实参命名；`&mut` 传给 `&` 参数时重借用为共享；闭包是否需要 drop 看它的环境。还没做：整数和浮点的方法（gennum 生成的 `num`，依赖 `String`，放到 E3）；`Rc<dyn Trait>`（`Rc` 的 unsize 强制转换）。
- E3 已完成（2026-12-08）。`String`（`Vec<u8>` 上）和 `str` 的方法（Rust 的 `Pattern`：`&str`、`char`、`FnMut(char) -> bool`；`split` 一族、`matches`、`match_indices`、`trim_*_matches`、`replacen`、`parse`）、严格的 UTF-8 校验（`Utf8Error::error_len`）、`from_utf8_lossy`；`char` 和 Unicode 表从 `lib/std` 搬来；`slice::SliceIndex`（`get`/`get_mut`/`Index` 都经它）；切片的方法（稳定的归并排序带 Rust 的 hole guard，比较函数 panic 时元素不丢不重；不稳定的 introsort 只交换；`binary_search`、`windows`、`chunks`、`Concat`/`Join` 等）；`num` 由 `tools/gennum.py` 的模板生成（`OWN` 分支：`ParseIntError` 带 Rust 的 `IntErrorKind`，`ParseFloatError`，都在 `num` 里）、`rt::float`/`int128`/`pow10` 搬来，浮点和 128 位整数的格式化；`borrow::{ToOwned, Cow}`；`Box<[T]>`/`Box<str>` 和 `Box` 的常用 impl；`error::Error`（`Box<dyn Error>` 的 `From`）；`TryFrom`/`TryInto`；fmt 的 Debug builder 照 Rust（`{:#?}` 经 `PadAdapter` 缩进，`debug_set`/`debug_map`）；模板字符串的洞是 `fmt::rt::Argument<'a>`，由 `new_<trait>::<T>(&x)` 生成，借用经函数签名活到 `Arguments` 用完。panic 的 payload 照 Rust 2021：`panic` 收 `PanicMessage`（`&'static str`、模板字符串、`String`），payload 是 `&'static str`（无洞的模板也是）或 `String`。编译器：NLL 检查被调函数的 where 子句（`T: 'static`、`'a: 'b`、trait 约束所依的 impl 头里的区域）；必须活过函数的局部变量借用在发散调用处也报错（E0597/E0515 分开）；闭包按方法调用接收者的 autoref 捕获（以前一律按值，`v.push(1)` 让闭包变成 FnOnce）；`F: FnOnce` 实例化成实现 Fn trait 的类型（`AssertUnwindSafe`）时改成 `call_once`/`call`/`call_mut`；`#[track_caller]` 函数自己的越界和溢出 panic 报调用者的位置；`$OUT_DIR` 的模块在 crate 里按 `$OUT_DIR/x` 命名（同一个包在别的目录用缓存的库时模块是空的）。还没做：`Box<dyn FnOnce()>` 按值调用（E5 和线程一起）；`Box<F: ?Sized>` 的 `Fn`/`FnMut`；`Rc<dyn Trait>`。
- E4 已完成（2026-12-08）。`collections`：`HashMap`/`HashSet`（SwissTable 的可移植实现 `collections/table.navi`：7 位哈希的控制字节、8 字节一组用 u64 位运算探测、只在探测可能经过处留墓碑、最多 7/8 满；`hash::RandomState` 是 SipHash-1-3，密钥来自 OS 随机源，每个新的 RandomState 第一个密钥加一，同 Rust）、`BTreeMap`/`BTreeSet`（每节点至多 11 个键的 B 树，节点是 `Vec`，插入分裂、删除时借兄弟或合并；`entry` 插入时跟踪值穿过分裂的位置；`range` 支持各种边界、双向迭代）、`VecDeque`（环形缓冲）、`BinaryHeap`（`PeekMut` 析构时下沉）；API、迭代器、比较、`Hash`、`Debug` 照 Rust。还有 `array::IntoIter`（数组按值迭代）、`Iterator` 的 `cmp`/`partial_cmp`/`eq` 等和 `flatten`/`fuse`/`scan`/`map_while`/`cycle`/`unzip`、`mem::needs_drop`、`ptr::swap`、元组 `(Bound, Bound)` 的 `RangeBounds`。编译器：部分 move 出的枚举照 Rust 的 open drop（枚举自己的标志在任何部分被 move 时清掉，多字段变体的字段各有标志，move 出该变体时从枚举的标志置上；以前取第一个被 move 部分的标志，从第二个变体 move 出时枚举又被 drop 一次）；从 `*b`（`Box`）按值解构的模式先把值 move 出盒子（`Box::into_inner`）；`String` 的 `Hash` 同 `str`。还没做：常量提升（`[1, 2].iter()` 的临时数组提升成 `'static`）；`Iterator::try_fold`/`try_for_each`（要 `Try` trait）。
- E5 已完成（2026-12-08）。原子操作按 1/2/4/8 字节生成（arm64 的 ldar/stlr/casal/ldaddal 等按 size 字段，amd64 的 lock cmpxchg/xadd/xchg 按前缀和字节操作码，wasm 按宽度读写；`atomic_cxchg` 返回读到的值；全屏障 dmb ish/mfence），`sync::atomic` 由 gennum 模板生成（所有操作都按 SeqCst 做，比要求的强：spec/std-diff.md）；`Arc`/`Weak`；OS 线程（`thread::spawn`、`Builder`、`JoinHandle::join` 的 `Err` 是 panic 的 payload、`scope`、`current`、`park`/`unpark`、`sleep`）；panic 的状态（catch_unwind 链、payload、unwind 停止的帧、Thread）按线程放在 OS 键后面，panic 消息带线程名；`own` 模式下 `extern "C" fn` 的 C 入口直接跑在 C 栈上（不经旧运行时）；sys 的 futex（Linux futex、macOS `__ulock_wait`/`__ulock_wake`、Windows `WaitOnAddress`）上照 Rust 的 futex 实现做 `Mutex`/`RwLock`/`Condvar`（带毒化）、`Once`/`OnceLock`/`LazyLock`、`Barrier`、线程的 parker；`mpsc`（`channel`、`sync_channel`，0 是会合通道；不做 mpmc：用户 2026-12-08）；`#[thread_local] static` 展开成 `LocalKey::new(|| init)`，每个 LocalKey 一个 OS TLS 键（偏离原设计的"每线程一块、一个键"：crate 分开编译，统一布局要链接时做；键有数量上限，macOS 512、Windows FLS 128）；`static` 的类型要 `Sync`；`time::Duration`/`Instant`、最小的 `io::Error`；`NonZero*`。编译器顺带修了：闭包按值传给 `FnOnce` 但闭包体按引用用环境时调用后不 drop（捕获的 `Arc` 泄漏）；`consumes`/`uses` 互相回落的无限递归；`const unsafe fn`、`unsafe fn(..)` 指针类型的解析；`unsafe fn` 只在调用处要求 unsafe 块。还没做：`Box<dyn FnOnce()>` 按值调用（vtable 要一个按值调用的 shim）；`Arc<dyn Trait>`/`Rc<dyn Trait>`；macOS 以外的线程、futex 只在 CI 上验证。
