# navi std 与 Rust std 的差异

navi 的标准库照搬 Rust std：模块路径、类型名、trait 名、方法名、签名（包括生命周期）、`Drop` 的行为都相同。本文件列出**所有**偏离 Rust 的地方。规则见 [language.md](language.md) 1.14；每增加一处偏离，都要先在这里登记。

> 状态：按 [docs/ownership.md](../docs/ownership.md) 改写（2026-12-07，阶段 A），描述新的 std（过渡期在 `lib/std2`）。原来因为有 GC、没有 Drop/move/生命周期而偏离 Rust 的条目（显式 `close()`、引用语义的集合、去掉生命周期的签名、`Drain` 立即取走、锁不带数据等）在新 std 里都和 Rust 一样，已删除；见 git 历史里的本文件。写 `lib/std2` 时逐条核对下面的条目。

## 1. 统一的改写规则

| 规则 | Rust | navi | 原因 |
|---|---|---|---|
| 宏 | `println!`、`panic!`、`assert_eq!`、`format!`、`format_args!`、`write!`、`vec!`、`include_str!`、`pin!` | 普通函数和模板字符串（language.md 1.14）：模板字符串是 `fmt::Arguments`（`format_args!`），`` `...`.to_string() `` 是 `format!`，`w.write_fmt(`...`)` 是 `write!`，`Vec::from([..])` 是 `vec!` | 没有函数式宏 |
| crate | `core`、`alloc`、`std` | 只有 `std`，`core`、`alloc` 的东西在 `std` 的同名路径下 | 简化 |

## 2. 新增的 API

| API | 说明 |
|---|---|
| `std::io::{print, println, eprint, eprintln}` | 代替 `print!` 系列宏，参数类型 `impl Display` |
| `std::panic::{panic, assert, assert_msg, assert_eq, assert_ne, todo, unimplemented, unreachable}`（都在 prelude 里） | 代替对应的宏，带 `#[track_caller]`；`assert(cond)` 失败时的消息是 `assertion failed: 条件的原文`（同 Rust；由 `#[caller_args]` 传入）；自定义消息用 `assert_msg(cond, msg: impl Display)`（Rust 的 `assert!(cond, "...")`）；没有 `debug_assert!` 系列：只有一种构建模式，断言一直生效；`assert_eq<A: PartialEq<B> + Debug, B: Debug>(left: A, right: B)` 和宏一样允许两边类型不同；参数按值传，非 `Copy` 的会被 move（宏是借用），之后还要用时传引用：`assert_eq(&v, &expected)` |
| `include_str(path)`、`include_bytes(path)` | Rust 的 `include_str!`、`include_bytes!`，做成编译器认识的函数（prelude 里）：参数是字符串字面量，路径相对于调用所在的文件；`include_bytes` 返回 `&'static [u8]`（Rust 是 `&'static [u8; N]`） |
| `std::pin::pin(v)` | Rust 的 `pin!` |
| 异步执行器（`std::task::{block_on, spawn, spawn_blocking, JoinHandle}`）和异步 IO（`std::net::aio`、`std::time::aio`）、`std::future::{join, select}` | Rust 的 std 不带执行器（language.md 1.11）；API 照 tokio 的常用部分（`spawn`、`spawn_blocking`、`JoinHandle`、`net::TcpListener`/`TcpStream`/`UdpSocket`、`time::sleep`/`timeout`/`interval`），细节在阶段 F 定 |
| `Location::args()` | 调用处参数的原文：调用的是带 `#[caller_args]` 的函数时才有，否则是 `""` |
| `thread::cpu_count() -> usize` | CPU 数（同 Go 的 `runtime.NumCPU`） |
| `std::bench::Bencher` | `navi bench` 用（Rust 里是不稳定的 `test::Bencher`）：`iter(f)` |
| `std::hash::hash_one<T: Hash>(v: &T) -> u64` | 用 `DefaultHasher` 哈希一个值（Rust 的 `BuildHasher::hash_one`，navi 没有 `BuildHasher`，见第 3 节） |
| `std::any::type_name` | 和 Rust 一样，但名字不带模块路径（`Vec<i32>`，Rust 是 `alloc::vec::Vec<i32>`）；`TypeId`、`Any` 不提供 |
| `std::js`（只在 js-wasm32 上） | 同 Go 的 syscall/js：`global()`、`Value`、`Func::new` 让 navi 的闭包能被 JS 调用 |
| 第 6 节的模块 | http、tls、json、serde、regex、log、cli、csv、compress、crypto、base64/hex、chrono、rand、url、build |

## 3. 行为差异和简化

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| `hash::DefaultHasher` | SipHash-1-3（抗哈希洪水） | FxHash（快，但不抗攻击） | 编译器式负载优先速度 |
| 哈希器的选择 | `HashMap<K, V, S = RandomState>`、`BuildHasher`、`with_hasher` | 没有哈希器类型参数，`HashMap`、`HashSet` 总是用 `DefaultHasher`；没有 `BuildHasher`、`RandomState` | 简化 |
| `HashMap` 迭代顺序 | 随机种子 | 确定（取决于插入历史） | 便于编译器输出稳定 |
| `OsStr`/`OsString` | 文件名、环境变量、命令参数用 `OsStr` | 一律 UTF-8 字符串（Windows 上经 UTF-16 的 `*W` 函数，未配对的代理项读成 U+FFFD）；`Path`/`PathBuf` 基于 `str`；读到的非 UTF-8 名字按 lossy 转换 | 简化 |
| `f32` 解析 | 精确舍入 | 先精确解析成 `f64` 再转换（极少数情况下有两次舍入） | 简化 |
| `f32` 的数学函数 | 调用 `f32` 版本的 libm 函数 | 转成 `f64` 计算再舍入回 `f32` | 简化 |
| `char` 的分类和大小写映射 | 随 Rust 版本更新的 Unicode 版本 | 规则相同，表固定为 Unicode 15.0 | 表来自 Go 的 unicode 包 |
| `ParseIntError`、`ParseFloatError` | `kind() -> &IntErrorKind`，不同的失败消息不同 | 单元结构体，没有 `kind`；消息统一 | 简化 |
| `Range`、`RangeInclusive` | `RangeInclusive` 字段私有，有 `exhausted` 标志 | 字段公开，没有 `exhausted` 标志（取到类型的最大值时把另一端退一步表示结束）；没有 `contains`、`is_empty` | 结构体由编译器构造 |
| `env::vars`（Linux） | 读 libc 的 `environ` | 初始环境加之后 `set_var` 设过的名字，逐个 `getenv` | 链接器只导入函数，拿不到 `environ` 变量 |
| `env::home_dir` | 没有 `HOME` 时查 `getpwuid_r` | 只看 `HOME`（Windows：`USERPROFILE`） | 简化 |
| `thread::Builder::spawn` | 创建 OS 线程失败时返回 `Err` | 同 Rust | — |
| `panic = "abort"` | `Cargo.toml` 的 `[profile.*]` | `navi.toml` 的 `[profile]`（只有一种构建模式） | 只有一种构建模式 |

## 4. 网络（std::net）新增的

| 项目 | Rust | navi | 原因 |
|---|---|---|---|
| deadline | 没有（只有每次读写各自的 `set_read_timeout`） | 照 Go 的 `SetDeadline`：`TcpStream::set_deadline`、`set_read_deadline`、`set_write_deadline` 收 `Option<Instant>`，到点后读（写）失败（`TimedOut`）；和超时并存，取早的那个 | 一段交互（如一个 HTTP 请求）的总时限要用时间点 |
| `net::Dialer` | 没有（`connect_timeout` 只收一个地址） | 照 Go 的 `net.Dialer`：`timeout`、`deadline`、`keepalive`，`connect` 依次试名字解析出的地址并分配剩下的时间 | Rust 要靠 socket2 |
| `TcpStream::set_keepalive` | 没有（socket2 有） | `Option<Duration>`：打开或关掉 TCP keep-alive | — |

## 5. 暂时的差异（等 std2 补齐后消除）

| Rust | navi 现在 | 原因 |
|---|---|---|
| `Iterator::try_fold`、`try_for_each`（`Try` trait） | 不提供 | 没有 `Try` trait（以后加） |
| `[T]::get` 接受区间（`SliceIndex`） | 只接受下标 | 以后加 `SliceIndex` |
| `Iterator::eq`、`cmp` 等比较方法 | 不提供 | 与 `PartialEq`/`Ord` 的同名方法在整数字面量上的选择问题，要先改方法解析 |
| `HashSet` 的 `retain`、`drain`、`take`、`replace`，集合的运算符 `&a \| &b` 等 | 不提供 | 先做常用的 |
| 平台扩展 `std::os::fd`（`AsRawFd` 等） | 只有 `std::os::unix::fs`、`std::os::windows::fs`、`process::ExitStatusExt` | 先做常用的 |
| 泛型关联类型（GAT）、`LendingIterator` 一类 API | 不提供 | 语言还不支持 GAT |

## 6. 照着常用 crate 做的模块

Go 的标准库里有、Rust 要靠第三方 crate 的功能，navi 放进 std，API 照最常用的 crate（签名、生命周期、`Drop` 的行为都同 crate），规则同第 1 节（没有宏）。下面列出和 crate 不同的地方；http 建在 std 的执行器上（异步的 `Client`、`Server`，另有阻塞的 `blocking::Client`，同 reqwest），细节在阶段 G 定。

### std::url（url crate）

| 项目 | url crate | navi | 原因 |
|---|---|---|---|
| 国际化域名 | 用 IDNA 转成 punycode | 非 ASCII 的主机名返回 `ParseError::IdnaError` | 没有 IDNA 表 |
| `Url::host` | `Option<Host<&str>>` | `Option<Host>`（`Host::Domain(String)`） | 没有默认类型参数 |
| `url[Position::A..Position::B]` | 用 `Position` 区间切片 | `url.slice(Position::A, Position::B)` | 不能用自定义类型的区间做 `Index` |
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
| `http::get` / `http::post` | reqwest `blocking::get` 每次新建 `Client` | 共用一个默认 `Client`（同 Go 的 `DefaultClient`），连接复用 | 每次新建会留下打开的连接 |
| 复用的连接上请求失败 | 重发（hyper：请求未写出时） | 只重发可重放的请求：幂等方法（GET、HEAD、OPTIONS、TRACE、PUT、DELETE）或带 `Idempotency-Key`，且 body 可以再发（同 Go 的 `shouldRetryRequest`）；超时不重发 | POST 可能已被服务端处理 |
| 客户端超时 | reqwest `timeout` 是整个请求的时限（从开始连接到响应体读完） | 相同（同 Go 的 `Client.Timeout`）：连接、TLS 握手、发请求、等响应头、读响应体共用一个时间点，跟随的重定向也算在内，HTTP/1.1 和 HTTP/2 一样；超时后 HTTP/1.1 关掉连接，HTTP/2 只重置这个流。`RequestBuilder::timeout` 同 reqwest，替换客户端的。`connect_timeout` 同 reqwest，管 TCP 连接（名字的所有地址，同 `net::Dialer`）和 TLS 握手 | — |
| TCP keep-alive | reqwest `tcp_keepalive(Option<Duration>)` | 同名；默认每 30 秒（同 Go 的 `DefaultTransport`） | — |
| 服务端超时 | Go `ReadTimeout`、`WriteTimeout`、`IdleTimeout` | `Server::read_timeout` 同 Go 的 `ReadTimeout`：从请求开始（连接上后面的请求从它的第一行起）读完头和 body 的时限，是 deadline，慢慢发不会延长；`write_timeout` 同 `WriteTimeout`：从读完请求头到写完响应（处理函数的时间也算）；两者也管 TLS 握手；`idle_timeout` 同 Go；读请求超时直接断开，不回应答（同 Go）；不管 HTTP/2 的流 | — |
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
| `get_one::<T>` | 返回 `Option<&T>`，值在解析时按 value_parser 转换；类型不符时 panic | 返回 `Option<T>`：解析命令行时 value_parser 已检查过值（包括环境变量和默认值），取值时用 `T` 的 `FromStr` 从字符串转换；转换不了即定义与取值不符，panic（`try_get_one` 返回错误） | 没有 `Any`，不能存类型擦除的值 |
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
| `write_record` 结束只用 `write_field` 写出的记录 | `write_record(None::<&[u8]>)` | 传一个空迭代器（如空 `Vec`） | 写法差异 |
| `StringRecord` 的 `Index`（`&rec[0]`）、`Reader::seek`、`csv::invalid_option` 等 | 有 | 用 `get(i)`；其余没有 | 暂不需要 |
