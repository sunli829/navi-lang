# 进度记录

计划见 [plan.md](plan.md)。所有工作在分支 `m1-frontend`（worktree `.worktree/m1-frontend`）。

## 已完成

| 里程碑 | 状态 | 说明 |
|---|---|---|
| M0 | 完成 | spec、std-diff、CLI 骨架、CI |
| M1 | 完成 | parser、名称解析、签名收集、函数体类型检查、穷尽性检查、impl 一致性、`navi check` |
| M2 | 基本完成 | MIR、解释器、std 子集实现、GC shape 实例分析、`navi run` / `navi test`；未做：MIR 优化（常量折叠/DCE/内联）、编译期 const 求值（目前 const 在运行时求值，数组长度用 AST 常量折叠） |
| M7 | 完成（自举所需部分） | 整数/浮点方法（`tools/gennum` 生成 `num.navi`）、精确浮点解析（与 strconv 逐位一致）、`collections::{HashMap, HashSet}`、`hash::DefaultHasher`、`fs`、`path`、`env`、`process::Command`、`io::{Read, Write, BufWriter, Error}`、`str::pattern::Pattern` 及大量 str/String/slice/Vec/Option/Result/Iterator 方法（rev、zip、chain、flat_map、sum、sort_by 等）；OS 功能经 `std::rt` 的 intrinsic，解释器用 Go 实现，原生用 libc；修了两个 stage0 类型检查 bug（发散的 then 分支、绑定类型未规范化）；偏离记录在 spec/std-diff.md 第 5 节 |
| M6 | 完成（stage0 构建 M:1；navic 构建 M9 起 M:N） | `std::rt::sched`（navi 写）：绿色线程 G、FIFO 运行队列、`swapcontext` 式切换（arm64/amd64 各一段汇编）、每个 G 独立的懒提交栈（spawn 的 1MB，主线程 64MB）、函数序言检查栈界限（溢出报 `fatal error: stack overflow`）；`thread::spawn/join`、mpmc channel（有界/无界/无缓冲）、`select` 原生实现，算法与解释器一致；死锁检测；GC 扫描所有 G 的栈；golden 测试含 2 万线程、百万元素流水线、跨线程 GC |
| M5 | 完成（Linux/Windows 未在本机实测） | 与架构无关的 lowering（`backend/lower` + `Machine` 接口）、arm64 和 amd64 两套 Machine（编码器都与系统汇编器逐条对拍）、Mach-O/ELF/COFF 写出器、`--target`（macos-arm64、macos-x64、linux-x64、linux-arm64、windows-x64）和 `-c`；macos-x64 在 Rosetta 下通过全部 golden 测试；Linux/Windows 目标文件用 llvm-readobj/objdump 校验了结构、重定位和未定义符号，实际运行交给 CI 矩阵 |
| M4 | 完成 | `std::rt::gc`（navi 写）：按尺寸分级的 span、非移动 mark-sweep、支持内部指针、无指针类型的 noscan span、GOGC=100 式触发、大对象 span 复用；panic 沿帧指针链展开并执行每帧的 defer；MIR 新增 `StorageLive`，被取地址的局部变量在声明处装箱（每次循环迭代是新变量，和 Go 一致，解释器也修正了）；GC 压力测试（约 2GB 分配，峰值 RSS 约 7.5MB） |
| M3 | 完成（单线程） | codegen 规划（shape 分组、字典槽、vtable）、arm64 编码器（与系统汇编器逐条对拍）、MIR→arm64、Mach-O 目标文件、`cc` 链接、`navi build`、`navi run` 默认走原生；原生运行时 `std::rt::native`（navi 写，经 `extern "C"` 调 libc）、精确浮点格式化 `std::rt::float`；tests/run 全部 golden 测试原生通过（threads 除外，等 M6） |

## 与计划不同的地方（已在 spec / std-diff 中记录）

- 默认类型参数提前到 M1（师傅决定）。
- `dyn`：navi 没有 `Sized`，任何 trait 都能做 `dyn`，不可经 dyn 调用的方法（泛型、按值 self、提到 Self）不进 vtable（spec 1.5）。
- 原始指针字段由 GC 当作可能的堆指针扫描（std 用它实现通过 `&self` 修改的共享结构，相当于 `UnsafeCell`）。
- 基本类型和结构化类型（元组、数组、引用）的 lang trait impl 由编译器内建（Rust 在 core 里用宏写；navi 没有宏）。
- 引用上的算术运算（`&i32 + i32`）由内建 impl 提供（Rust 的 forward_ref impl）。
- `Step` trait（std::iter::Step）由编译器为整数和 char 内建。
- 枚举的 GC 指针图取各变体的并集，GC 需检查候选字是否真的指向堆（非移动 GC 下安全）。
- 关联类型上的约束（`type IntoIter: Iterator<...>`）作为隐含的 where 子句。
- M3 的原生运行时暂时经 `extern "C"` 调 libc（calloc/write/exit/memmove/fmod），没有用计划里的 `.s` 汇编器；系统调用层的抽象和"调 C 前切换系统栈"随 M6 的可增长栈一起做。
- M5：Linux 也经 libc（`cc` 链接）而不是直接 syscall；交叉编译只生成目标文件（`navi build --target T -c`），链接需要目标平台的工具链，M9 的自研链接器解决。Windows 运行时用 `_write`、`VirtualAlloc`（先保留地址空间再按 span 提交），大于 4KB 的栈帧逐页探测。外部 C 函数的地址作为值（`extern "C" fn` 指针）在 Linux PIE 下需要 GOT 重定位，暂不支持。
- 新增属性 `#[link_name = "..."]`（同 Rust），用于 extern 函数改名。
- **M6 是 M:1 调度**（计划是 G-M-P 多 OS 线程并行 + 并发 GC + 写屏障）：所有 G 在一个 OS 线程上协作调度，语义和解释器的 GIL 一致，没有并行。M9 起 navic 构建的程序是 M:N（见 M9 一节），stage0 构建的仍是 M:1；GC 仍是 stop-the-world，不是并发的；栈是固定大小的懒提交虚拟内存，不做复制增长，所以每个活着的 G 至少占一页物理内存（macOS arm64 一页 16KB），百万级线程做不到。并行调度（M:N）、可增长小栈（栈复制）和并发 GC 都需要更多的运行时机制（原子操作、线程本地 G、STW 协调、写屏障），留到 M9 之后，等自举完成再做。
- **GC 扫描是保守的**（计划写的是精确 GC + stack map）：栈、static 和需要扫描的堆对象都逐字检查"是否指向已分配对象（含内部）"；不含指针的类型（字符串缓冲、数值数组）放在 noscan span，不扫描。这样做可行，是因为生成的代码不在寄存器里跨调用保存值，且被取地址的局部变量都在堆上，栈上没有指向栈的指针（M6 移动栈时只需修正帧链和返回槽这两种已知位置）。代价是整数恰好像堆地址时会误保留对象。精确的类型位图留到 M9 性能阶段。
- shape 分组的键除了各局部变量的 shape，还包含类型实参的 shape（同 Go）：泛型代码可能经指针访问 `S<T>` 的字段，偏移取决于 T，而局部变量看不出来。

## 设计要点（实现时的决定）

- 解释器：Miri 式内存（字节 + 指针重定位）；每帧按具体类型执行；全局解释器锁（GIL），阻塞时释放。
- 运行时接口：`std::rt` 里的 `#[intrinsic]` 函数（alloc、copy、write、panic_raw、spawn/join、chan_*、select_cases、fmt_float、slice/str 原语）。解释器用 Go 实现；原生后端由编译器内联或用 navi 运行时实现。
- 模板字符串：每个 `${}` 生成一个格式化闭包，`fmt::Arguments { pieces: &[Piece] }`，`Piece::Arg(fn(&mut Formatter) -> Result, Spec)`。
- 闭包：被捕获的变量放在堆 cell 里，闭包值 = (代码指针, 环境指针)，环境是 cell 指针的元组。
- GC shape：瘦指针/胖指针/dyn 指针/闭包各为一个 shape，其余类型按自身；每个具体实例化一份字典。

- 原生 ABI（arm64）：x0 = 上下文（函数实例的字典；闭包是环境指针，字典在环境 -8 处），x8 = 返回槽地址，x9 = 调用者 Location（`#[track_caller]`），参数按 8 字节对齐放在调用者栈上；没有寄存器跨调用保存，所有 MIR 局部变量都在栈帧里。
- 字典：每个槽 16 字节 = (代码, 上下文) 或 (vtable, 0)；vtable 每个 dyn 方法一项 (代码, 上下文)。
- 被取地址的局部变量（还没有逃逸分析）在 MIR 里一律装箱（`StorageLive` 处分配新 cell）；以后加逃逸分析减少堆分配。
- defer：每次 `defer` 分配一条记录 [next, code, ctx, argsize, retsize, loc, args...] 挂在帧的链表上（每个帧 x29-32 处是链表头），返回时由 `_navi_rundefers` 依次调用；panic 时 `std::rt::native::unwind` 沿帧指针链到 main 的帧为止，逐帧执行 defer，然后打印 panic 信息并以 101 退出（与解释器、Go 的顺序相同）。
- 算术溢出、除零、移位溢出的检查直接生成在代码里，失败时调 `std::rt::native::panic_raw`；越界调 `panic_bounds`。

## M8 自举（完成）

用 navi 重写的编译器在 `compiler/`（navic），按 stage0 的包逐个移植，每移植完一层就用调试输出和 stage0 逐字节对比（`tools/selfcheck.sh`，覆盖 tests/ 下全部 47 个 crate 和编译器自身）：

| 阶段 | 状态 | 对比方式 |
|---|---|---|
| 词法、语法 | 完成 | `navic parse`（AST 的 S 表达式）与 stage0 一致 |
| 名称解析 | 完成 | `resolve-dump`（每个路径、绑定的解析结果） |
| 类型检查 | 完成 | `types-dump`（所有签名，及每个函数体里每个表达式、局部变量、模式的类型、被调对象、隐式转换），错误信息逐条一致 |
| MIR 构建 | 完成 | `mir-dump`（每个函数体和闭包的 MIR 打印） |
| 布局、shim、代码生成规划、lowering、arm64、Mach-O、驱动 | 完成 | `build -c` 的目标文件与 stage0 逐字节相同（全部 22 个运行测试和编译器自身） |
| 自举 | 完成 | `tools/bootstrap.sh`：上一个 release 的 navic（`tools/bootstrap-version`，现为 v0.0.1）→ stage1 → stage2 → stage3，stage2 与 stage3 逐字节相同（原来从 stage0 引导；两条路得到的 stage2 逐字节相同） |

（当时）navic 只生成 macos-arm64（Mach-O）；amd64、ELF、COFF 后来在 M9 移植过来了（见 M9 的“其他平台”）。navic 编译自身约 48 秒（stage0 约 0.6 秒），生成代码没有寄存器分配、没有内联、所有被取地址的局部变量都装箱，这是 M9 性能工作的起点。

移植中的做法：
- Go 里以指针为键的 map 改成以 id 为键：AST 节点带全局唯一 id，`Def` 带下标 id，类型带驻留 id；为 `impl Trait` 参数合成的类型参数从 0x40000000 起编号。
- Go 里遍历 map 会产生输出差异的地方，stage0 改成按记录顺序遍历（不改变行为，只让结果确定）：类型检查的结果记录、MIR 按定义顺序构建（闭包编号因此固定）、装箱时被取地址的局部变量按编号处理。
- 发现并修正的 stage0 bug：发散的 then 分支、绑定类型未规范化、or 模式的绑定（每个分支一个新局部变量）、`&mut T: Clone`、const 每次使用都求值、静态初始化顺序。

## M9（基本完成；未达成与 go build 持平，未做函数粒度增量缓存）

- 自研链接器（`compiler/src/link.navi`）：navic 直接产出 PIE 的 Mach-O arm64 可执行文件，导入函数经 stub + GOT 由 dyld 非惰性绑定，数据里的绝对指针由 dyld rebase（LC_DYLD_INFO_ONLY 的 opcode 格式），带 ad-hoc 代码签名（CodeDirectory，SHA-256 逐页哈希，`compiler/src/sha256.navi`），不再依赖 cc/ld；`NAVI_LINKER=cc` 仍可用系统链接器。自举（stage2 == stage3）和 22 个 golden 测试通过。
- 性能：师傅定的目标是与 go build 持平，性能优先。基准是 `go run ./bench/gen -lines 10000 -out /tmp/bp10`（约 9k 行 navi + 7k 行 std，等价的 Go 程序；两边都输出 `total 173105`），在 M 系列 Mac 上测：

  | | navic | go build |
  |---|---|---|
  | 冷编译（navic 每次都编 std） | 42s → **2.5s** | 0.45s（std 已在缓存里）；清空缓存后 2.1s（含 std，5.4s CPU 并行） |
  | 无改动重编译 | **0.03–0.06s**（构建缓存） | 0.07s |
  | hello world | 0.59s（几乎全是 std 前端） | — |
  | navic 自编译 | 48s → **6.3s** | — |

  做过的事（按收益排）：
  - trait 选择先按 self 类型的最外层构造器过滤 impl（types 阶段 −60%，存活堆 326 → 104 MiB）；
  - 逃逸分析（Steensgaard 指向分析 + 过程间摘要；trait 调用按 self 类型头部只合并可能的 impl；extern C 不保留指针；摘要用依赖工作表求不动点）：装箱减少，HashMap 查找等热路径不再分配；
  - 寄存器提升（callee-saved x19–x28）、基址+偏移寻址、switch 直落；
  - 结构化类型驻留、normalize/deref/方法解析缓存、布局与 shape 缓存；
  - 只为从 main、运行时和语言函数可达的函数体建 MIR、做逃逸分析（其余按需构建，保守装箱）；
  - String 模板直接降级（不再生成闭包和堆单元）；`Vec::extend_from_slice` 对按位可复制的类型直接拷贝（新 intrinsic `is_copy_clone`，stage0 一律回答 false）；`DefaultHasher` 按字处理；
  - GC：分配快路径、除法换乘法、`std::gc::set_min_heap`（navic 从 256 MiB 才开始回收，同 Go 编译器的做法）；
  - 链接：镜像只哈希一次（UUID 由各页哈希导出）、SHA-256 轮函数展开；
  - 构建缓存（`compiler/src/cache.navi`，同 Go 的 action cache）：键 = 编译器 UUID + 选项 + 路径 + 相关环境变量，命中条件是本次读过的每个源文件 SHA-256 不变；`-a` 强制重编，`NAVI_CACHE=off` 关闭。`navi clean --cache` 清掉构建缓存（git 依赖的下载 `pkg` 默认也在缓存目录里，不动），`navi clean --pkg` 清掉 git 依赖的下载（同 Go 的 `go clean -cache`、`-modcache`；参数照 clap 用两个横线）；不给参数报错。5 天没用到的条目照旧自动删；编译器自己开发时每个新编译器都存一整套，一天能攒几十 GB（2026-12-01 本机 25.7 GiB）。

  完整的对比见 `docs/bench.md`（`tools/bench.sh`）：1 万行冷编译 2.6s 对 0.38s，10 万行 24s 对 2.7s，无改动重编译 0.03s 对 0.10s。10 万行曾经是 50s：`DefaultHasher` 对只在高位不同的键（`id << 32`）产生低位相同的哈希，HashMap 严重聚集，加了终混合后恢复线性。

  还差的：冷编译仍是 go build（std 已缓存）的约 7 倍。剩余时间分布平坦（parse+resolve 0.37s、types 0.57s、mir 0.6s、plan 0.35s、codegen 0.42s、link 0.21s），其中约 0.55s 是每次重编 std 的前端。再往下要靠：std 前端结果的缓存（需要序列化类型和 MIR）、MIR 内联小函数、函数粒度并行（需要 M:N 多线程运行时和线程安全的编译器数据结构）。
  试过但回退：GOGC=200（被 set_min_heap 取代）、早期的小函数内联实验。

  编译器内部并行（M:N 运行时之后；navic 自己编出来的 navic 才是多线程的，stage0 编出来的 stage1 仍是 M:1）。输出与线程数无关：`NAVI_MAXPROCS` 为 1、3、8、16 时编出的编译器和 10 万行项目逐字节相同，这是每次改动都要做的检查。
  - 解析：按 `mod` 声明一层一层发现文件，同一层的文件在多个线程上解析；解析器有自己的 `IdGen`，每个文件按发现顺序和文件大小分到一段 id（`NAVI_STAGE0=1` 时保持串行编号，selfcheck 用）。
  - 类型检查：函数体分给多个线程，每个线程一份 `Collector` 浅拷贝（错误、BodyInfo、隐藏类型各自收集，结束后按定义顺序合并；常量求值加锁；inherent 表事先建好）。`Ctx` 的驻留表分成 64 片，并行时每片一把锁，类型 id 改成"分片 + 65 × 序号"（id 只用作身份，不影响输出顺序）。
  - MIR：从根出发一层一层构建可达函数，同一层在多个线程上构建（每个函数一份 `Program` 浅拷贝，闭包在函数内编号）；每层先并行检查这一层里还没检查的 std 函数体；`Info` 的惰性查询（body、hidden_of、normalize、deref_target）在并行时持一把可重入锁（用新加的 `std::thread::current().id()`）；MIR 和 AST 的 id 改用新加的 `std::sync::atomic::AtomicUsize`。逃逸分析的摘要不动点保持串行（Gauss-Seidel 式，结果依赖顺序），其后的 keep 和装箱并行（`util::par_for`）。
  - trait 求解：`Info` 的查询（normalize、resolve_method、deref_target）只在读写缓存时持锁，求解本身在锁外、用 Collector 的一份副本做（两个线程可能算同一个查询，结果相同）。
  - plan：实例按层遍历（运行时的实例先走完，它们的静态变量先初始化——生成代码经运行时分配内存，实例图里看不到这条依赖）；每层先在多个线程上做一遍只读的遍历，把具体类型、方法解析的缓存填好、算出每个实例的形状键，然后按顺序真正遍历和分组。没有类型参数的实例直接用函数 id 作组键。
  - 逃逸分析按调用图自底向上（同 Go）：先并行地找出每个函数用到哪些函数的摘要，再按强连通分量从被调用者往上算，单个函数算一次、互相递归的一组迭代到不动点，同一深度的分量并行。
  - 单线程热点（剖析驱动）：类型上的判断（有无推断变量、投影、Self、occurs）不再用闭包遍历（每次都要分配）；整数、bool、char 的 Hash 调用 `Hasher::write_u64`（新加 Rust 的 `write_u8`…`write_u64`），DefaultHasher 一次混一个字；HashMap 扩容直接用清零的内存当空表（`Vec::set_len`）；汇编器缓冲跨函数复用；trait 选择先做不实例化的结构预筛，具体查询（无变量、参数、投影）的选择结果跨函数、跨线程缓存（求解中报过错的不缓存）；查询缓存分 16 片各自加锁。
  - 锁争用：链接改用符号编号，不再按名字查表；后端合并时每个函数的字符串和位置只编号一次；GC 延迟清扫（同 Go），分配时持锁最多扫 256 个 span，其余由清扫 G 做；写屏障按 M 缓冲标记的对象，满 256 个才共享。
  - 后端：工作线程先取最大的函数（同 Go），每次 4 个；类型驻留、布局和类型检查器的缓存在锁后面，布局、字段类型按线程缓存，不含类型参数的类型不拿锁；字符串和位置先用占位名（`%S<i>`/`%L<i>`），按函数顺序合并时才起正式名字，闭包按组内编号。
  - 链接：代码签名的页哈希多线程计算。
  - 顺带发现并修掉的编译器 bug：闭包捕获 `self` 时，`self` 的堆单元会占掉下一个参数的局部变量槽（stage0 和 navic 都有；stage0 冻结，所以编译器源码里不让闭包捕获 self）。`tests/run/closure_self.navi`。
  - 结果（8 核）：bp10 1.75s → 0.93s（go build 0.37s）；10 万行 20.8s（STW GC）→ 8.4s（go build 2.7s），其中 parse+resolve 1.0s → 0.73s、types 3.9s → 1.3s、mir 3.8s → 2.1s、plan 2.9s → 1.6s、codegen 3.2s → 1.8s、link 1.8s → 0.9s；自编译 4.9s → 3.0s。见 `docs/bench.md` 第三轮。

- 语言和工具（都只在 navic 里，stage0 冻结；std 里 stage0 编不了的部分用 `#[cfg(feature = "navic")]` 藏起来，含新语法的放在单独的模块文件里，stage0 不会去读）：
  - `panic::catch_unwind` / `resume_unwind` / `PanicPayload`：每个 G 有一串 catch 记录，`try_call` 用 setjmp 式的上下文保存（`_navi_setjmp`/`_navi_longjmp`，存 x19–x28、fp、lr、sp），panic 先打印消息、执行到 catch 帧为止的 defer，再恢复上下文；`thread::spawn` 用它包住线程函数，`join()` 返回 `Err(PanicPayload)`；`tests/run/catch.navi`。
  - `i128` / `u128`：16 字节整数（对齐 8），MIR 降级时把 128 位的算术、比较、移位、取反、数值转换和 switch 改写成 `std::rt::int128` 的调用（两个 u64 半字实现，debug 构建检查溢出、除零）；Display/Debug/十六进制、Hash/Ord 等 shim、常用方法（MIN/MAX、wrapping/checked/saturating、pow、count_ones…）；`Duration::as_nanos` 等改回 `u128`；`tests/run/int128.navi`。字面量最大到 `u64::MAX`。
  - const 泛型：`const N: usize` 形参（项和 impl 上）、实参（字面量、`{ 表达式 }`、别的 const 形参）、从数组长度推断、函数体里 `N` 作值、`[x; N]`；类型上新增 `K_CONST`，长度是形参的数组把长度类型放在 `ret` 里；std 增加 `From<[T; N]> for Vec<T>`；`tests/run/constgen.navi`。不支持含形参的常量表达式（`[T; N + 1]`）。
  - DWARF：debug 构建写 `__DWARF` 段（DWARF 4：编译单元、每个函数一个 subprogram、行号表——行号来自调用、带检查的算术和函数入口），lldb 可以按 `文件:行` 下断点、看源码和带行号的回溯；还没有变量和类型信息。
  - `navic test` / `navic bench`：编译器为 `#[test]` / `#[bench]` 函数合成入口，调用 `std::rt::testing` 的运行器；测试在 `catch_unwind` 里跑，可按名字过滤；基准用 `std::bench::Bencher::iter`（约 0.5 秒自适应迭代），也支持无参的 `#[bench] fn`；`std::hint::black_box`；`tests/harness`。
  - 构建缓存、`std::gc::{collect, stats, set_min_heap}`、`-timings` 显示 GC 统计、`NAVI_STAGE0=1`（让 navic 的 dump 与 stage0 可比，selfcheck 用）、测试标记 `// stage0: skip`。
- **M:N 调度**（navic 构建的程序；`lib/std/src/rt/sched.navi`）：
  - G 跑在最多每个 CPU 一个的 OS 线程（M）上（`NAVI_MAXPROCS` 可改）；每个 M 在自己的调度记录 g0 上跑调度循环，G 阻塞时把运行时锁交给 g0，g0 取下一个可运行的 G，没有就在条件变量上睡。只有一个 OS 线程时不加锁，所以 navic 自己这类单线程程序几乎没有开销。
  - x28 固定指向当前 G（寄存器提升改用 x19–x27），函数序言比较的栈界限是 G 记录的第一个字；栈检查失败走可恢复的 `_navi_morestack`。
  - 一把运行时锁（pthread mutex）保护调度器和堆；channel 和线程句柄各有一把自旋锁（select 按地址顺序锁住涉及的 channel），G 挂起时由 M 的 g0 在切换之后释放它持有的对象锁，只有唤醒 G 时才拿运行时锁。小对象从每个 M 自己缓存的 span 分配，不加锁（Go 的 mcache 思路），span 用完才在锁下换。
  - 停住所有 G（STW）：收集者持锁，把正在运行的 G 的栈界限改成毒值，G 在下一个函数序言进入 morestack 停下；阻塞在锁、`write`、`system`、文件读写里的 G 在进入前保存了栈指针和寄存器，收集者用 CAS 认领。
  - 并发 GC（Dijkstra 插入写屏障 + 黑色分配）：一个周期先短暂 STW 标记根（栈、寄存器、静态区）并打开写屏障，然后一个标记 G 在程序运行的同时排空标记栈；生成的代码在每次往堆里写含指针的值后检查 `_navi_gc_marking`，打开时调 `gc_wb` 标记写入的指针，运行时的内存拷贝（`rt::copy`、channel 的环形缓冲）同样着色；标记期间分配的对象直接是黑的（arena 里周期开始后才有的 span 不扫描）。最后再 STW 一次：重扫栈和静态区（它们没有屏障）、排空、清扫。G 记录的第二个字 `nopreempt` 保证写入和着色之间、标记 G 取出一个对象到扫完之间不会被 STW 打断（否则那个指针会漏标）。如果标记期间程序又分配了同样多，分配的 G 自己把周期做完。`NAVI_GCSTW=1` 退回 stop-the-world，`NAVI_GCVERIFY=1` 在每次并发标记后重扫所有已标记对象，发现漏标就报错。
  - 可增长的栈：spawn 的 G 的栈从 64KB 开始（主线程固定 64MB）。栈检查放在建帧之前，比较的是 `SP - 帧大小`；不够时 `_navi_morestack` 保存全部寄存器、把自己的 SP 和所需字节数记在 G 里，`sched::morestack` 分配至少两倍大的新栈，把已用部分复制过去，把复制出的每个落在旧栈范围内的字（保存的 FP、局部变量的地址、桩保存的寄存器）平移，再平移堆上 catch_unwind 记录里的栈地址；桩按返回的位移量移动 SP 和 FP 后恢复寄存器。旧栈在下一次 morestack 时释放。逃逸分析保证别的堆对象不会指向栈。上限 1GB。
  - 新 intrinsic：`current_g`/`set_current_g`、原子操作（casal/ldaddal/ldar/stlr）、`mstart_address`。
  - 实测：8 个线程的纯计算 2.31s → 0.34s；8 个线程同时大量分配 1.88s → 0.55s（每次都正确，连续 30 次）。并发 GC：100k 行项目的编译 20.8s（STW）→ 16.9s，峰值内存 1.89GB → 2.39GB（周期进行中堆还在长）；8 个线程大量改写老对象里指针的压力测试 3.7s → 2.4s，打开校验连续几十次都没有漏标。写屏障让 bp10 这类小项目慢约 4%（1.75s → 1.82s）。`tests/run/parallel.navi`、`gc_mutate.navi`、`stack_grow.navi`，golden 测试在 `NAVI_MAXPROCS` 为 1/2/3/4/16、`NAVI_GCVERIFY=1`、`NAVI_GCSTW=1` 下都通过。
  - 限制：没有调用的死循环会让 GC 一直等（Go 1.14 之前也这样）；用户自己的 `extern "C"` 阻塞调用没有进出协议；标记只有一个标记 G。
  - 调度器照 Go 的 GMP：每个 M 有自己的运行队列和 runnext 槽（被唤醒的 G 下一个就在唤醒它的 M 上跑），yield 的 G 进全局队列，没事做的 M 从别的 M 偷；空闲的 M 睡在自己的 note（互斥锁 + 条件变量）上，只有没有 M 在找活时才唤醒一个；这些路径都不拿运行时锁（G 停下时切到 M 的调度记录，由它释放 G 的对象锁、把 G 放回队列或回收），唤醒用 CAS 认领 G。channel 来回传的 pairs 1.6s → 0.2s（sys 7s → 0.1s）。
  - std::sync::Mutex 照 Go 的 sync.Mutex：自旋一会儿，再睡在锁自己的等待队列上，解锁时唤醒一个（原来把 G 放回运行队列空转，每圈都拿运行时锁）。
  - 分配器照 Go 的 mcentral/mheap：每个空闲 span 列表一把锁，堆一把锁，都只在 G 不会停下时持有，持锁时间缩到最短（新 span 在锁外初始化，领到的 span 在锁外清扫）；分配只在要收集时拿运行时锁，并在锁内再查一次。
  - channel 的等待分三个 FIFO 队列（等元素的接收者、等空位的发送者、等元素被取走的无缓冲发送者），一个元素只唤醒一个接收者、取走一个元素只唤醒一个发送者，close 唤醒全部；select 等待过之后会把用不上的唤醒转给它的其他 channel。1 万个 G 等同一个无缓冲 channel：17 秒 → 0.45 秒，10 万个 1.65 秒（`tests/run/chan_many.navi`）。
  - 并行标记：一半的线程做并发标记，各有自己的标记栈，多的工作放进共享池，空闲的标记 G 等一会儿没活就退出，最后一个收尾；最后一次 STW 把各标记栈、池和写屏障队列一起排空。多线程大量改写指针的压力测试 2.39s → 1.97s。
  - std：`sync::Mutex`、`sync::atomic::AtomicUsize`、`thread::current().id()`、`thread::available_parallelism`。
  - 顺带修的：macOS 会杀掉被原地覆盖写的已签名可执行文件，navic 现在先删再写输出。
- 泛型补齐（navic）：trait 方法可以返回 `impl Trait`（每个 impl 决定实际类型）；关联常量可以做数组长度（`[u8; T::N]`、`[u8; Self::LEN]`）。顺带修好：对函数返回的 `impl Trait` 值调用 trait 方法在代码生成里从来没对过（opaque 类型现在带着函数的泛型实参，具体化时揭开）。试过但没保留：GC 提前触发标记（Go 式 pacer），周期变多、到目标时要停世界收尾，总时间变差。
- 继续压串行阶段（navic）：
  - 名字解析按条目并行，每个 worker 写自己的表，最后合并；泛型参数的定义按条目顺序编号，局部变量用绑定它的节点编号，所以任何线程数下结果都一样。函数体里声明了条目的，之后再按顺序解析一遍。
  - 内联照 Go 的做法自底向上：按调用图分层，被调函数先内联完，同一层并行。
  - plan：调用目标在线程里就解析好，按序那一遍只登记实例；GC shape 编号化，每个 worker 有自己的缓存。
  - codegen：worker 做完一批函数，主线程立刻放进文本段，不再等全部做完。
  - `std::gc::set_percent`（同 Go 的 `debug.SetGCPercent`），navic 用 200%：编译器的堆里垃圾很少，峰值内存只多 8%。
  - `NAVI_GCTRACE=1` 打出每次收集是怎么结束的；`-timings` 加了每个阶段的 CPU 时间。
  - 修了两个老问题：
    - arm64 上帧超过 4KB 的函数，栈检查从来不触发。`add_imm` 拿检查自己用的 x17 当临时寄存器，结果用 SP 减帧大小算出来的值是错的。以前主 G 的栈有 64MB，所以没暴露。回归测试是 `tests/run/stack_frame.navi`。
    - `HashMap::clone` 按槽位顺序往一个从小长大的表里插，线性探测的链被堆得很长，10 万个符号要 1.3 秒。
  - GC 的扫描循环改成后端生成的叶子例程 `std::rt::scan_words`（arm64），只在碰到指向已分配、未标记对象的字时才回到 navi 代码，标记的 CPU 降了一半。代码签名和构建缓存的 SHA-256 在 macOS 上走 libSystem 的 `CC_SHA256`（用 CPU 的 SHA 指令），链接 0.55s → 0.34s。
  - plan 的线程在起草时就填好实例的 sites 和 targets，并按代码顺序列出会改动 plan 的事（实例、静态量、字符串、vtable）；按序那一遍只回放这个列表，不再走 MIR，产物逐字节相同。
  - 新 span 的对象用 bump 指针分配：不通过对象内存链接，也不清零（从没用过），sweep 时再把剩下的链起来。trait 选择的缓存也收那些变量已经代表具体类型的查询（先 resolve）；缓存的 selection 里内建关联类型也要 resolve，并检查不含变量（之前会把一个推断上下文的变量带进别的上下文）。
  - 修了 scan_words 引入的竞争：例程停下的那个字被并发运行的 mutator 改写了，回到 navi 代码重读后要再检查一遍。`tests/run/goroutines` 偶发的溢出 panic 和段错误就是它，修好后空闲时连跑 40 次全过。
  - 结果（tools/bench.sh，见 docs/bench.md 第五轮）：冷编译 1 万行 0.82s → 0.60s，10 万行 7.16s → 4.34s，是 go build 的约 1.6 倍（第四轮 2.2–2.7 倍）；自编译约 2.5s → 1.7s。
- 寄存器分配（navic 后端）：x19–x27 按活跃区间线性扫描分配（块间活跃性用数据流算，循环里活跃的局部区间自动延长），生命期不重叠的局部共用一个寄存器，不再是"用得最多的 9 个局部各占一个"。它们是 callee-saved，跨调用不用管；GC 照旧保守扫描栈，morestack 和上下文切换会保存寄存器。10 万行 4.0s → 3.0s，navic 小了 4%。tools/bench.sh 第六轮：冷编译是 go build 的 1.1 倍（1 万行）和 1.2 倍（10 万行）。剩下的代码质量问题：比较后先物化成 bool 再判断跳转、到下一条指令的跳转、寄存器之间多余的 mov、序言保存寄存器每个两条指令。
- 窥孔和内联（navic）：
  - 块尾的整数比较只被它的 switch 读时，直接比较后跳转，不再先物化 bool。
  - choose_registers 只遍历活跃集合里置位的位。
  - 运行时的叶子函数（什么都不调用的字读写、preempt_off/on 等）可以内联，运行时函数只内联叶子。
  - 10 万行 3.07s → 2.85s；tools/bench.sh：1 万行 0.41s（Go 0.36s），10 万行 2.98s（Go 2.62s），约 1.14 倍。
  - 试过但没保留（测不出差别）：把不依赖帧的 intrinsic 算作叶子、内联后重新判断运行时函数、内联大小上限 6 → 10、不跨调用的临时值放 x1–x7。
- 减少分配（navic）：按字节抽样的分配剖析（每 256KB 记一次调用栈，用过即删）显示 10 万行一次构建共分配约 2.5GB，分散在很多地方。最大的两处修掉了：choose_registers 每个函数重新分配全部数组（160MB，现在在函数之间复用）、impls_of_trait 每次查询都复制列表（88MB，现在返回共享的只读列表）。峰值内存 2.28GB → 2.08GB。剩下的大头：类型驻留 160MB、emit_out 117MB、小哈希表第一次插入 105MB、重定位里的符号名字符串 78MB。
- 内存剖析和少产生垃圾（navic）：
  - 写了存活剖析（GC 标记完成时看抽样对象还活不活，相当于 Go 的 inuse_space，用过即删）。10 万行在 plan 阶段的活堆约 700MB：MIR 约 245MB、类型（驻留的类型、推断变量、缓存）约 190MB、AST 和 token 约 70MB、plan 约 32MB。活堆里 91% 要逐字扫描，被扫的字只有 26% 是指针。
  - 摘掉 MIR 已建好的函数的类型检查结果，活堆几乎不变（那部分大多是本来就要留的表和缓存），没保留。阈值从 200% 降到 100% 只省 6% 内存、多 20% CPU，也没改。
  - 峰值内存 ≈ 最后一次 GC 时的活堆 + 之后 plan/codegen 产生的垃圾，所以从垃圾下手：
    - 调试行表存文件索引，不再每行复制文件名；
    - 重定位共用符号名，函数的重定位列表直接移交、不再深拷贝；
    - 占位符名按序号只做一次；worker 按文件号和位置找本函数的位置，不再拼 key；panic 点的文件名符号每个文件只找一次；
    - trait 选择缓存对至多一个参数的 trait ref 用数字做 key。
  - 以上产物逐字节不变。总分配 2.47GB → 2.07GB，峰值 2.28GB → 约 1.92GB，user CPU 14.6s → 13.7s。
  - MIR 瘦身：在每个阶段结束时强制收集一次来量活堆（类型检查后 313MB，MIR 后 616MB）。MIR 本身其实不大（25 万条语句、20 万个块），浪费在两处：
    - navi 的 `Vec::new()` 本身要分配，而大多数 place 没有投影、大多数常量没有 bytes——现在共用一个空列表；
    - 块平均只有 1.3 条语句，却按 4 条留了空间（每条语句 112 字节）——内联之后按长度收紧（新增 std `Vec::shrink_to_fit`）。
    MIR 后的活堆 616 → 572MB。剩下的 MIR 增长里，内联拷贝约 56MB，其余是类型替换和惰性检查的 std 函数体；再压表示（Operand 32 → 24 字节之类）只能省一二十 MB，没做。
  - 精确 GC（堆部分）试过，没保留，代码在分支 `precise-heap-wip`。照 Go 做了：每个类型的指针位图描述符（名字即内容，各线程无须协调）、span 的指针位（每字一位）、分配时写位、只扫指针字的叶子例程 `scan_ptrs`。自举、定点、GCVERIFY 都过了，但 user CPU 13.5s → 16.8s：标记只省约 10%（非指针字本来一次比较就跳过，贵的是指针字本身：查 span、查标记位、进出标记栈），分配时写位却贵得多。即使把写位优化到底，最好也只省总 CPU 的约 1.5%。精确 GC 在 Go 里换来的是正确性（不误留对象、栈能精确移动），不是速度。
- 精确栈图（照 Go 的 adjustframe）：栈增长复制时，不再把"看起来像旧栈地址的每个字"都平移，而是按每个函数的栈图来改。
  - 编译器为每个函数生成栈图：
    - 帧内哪些字可能是指针：按局部变量的类型；固定槽、结果缓冲、临时区、传参区按"可能是"处理；
    - 用了哪些 callee-saved 寄存器、各存在哪；
    - 每个调用点的返回偏移，以及 x19–x27 中哪些此刻放着活的指针（由寄存器分配的活跃区间算出）。
  - 还有一张"代码地址 → 栈图"的表 `_navi_ftab`，运行时用 intrinsic `func_table` 读取。
  - 和 Go 不同的地方：提升的局部放在 callee-saved 寄存器里，走帧时要追踪每个寄存器的值存在哪一层（用到这个寄存器的最内层帧决定它是不是指针）。
  - 运行时（std::rt）的函数里常把地址存成整数，所以整帧保守处理；Go 用 `nosplit` 和 uintptr 的约定解决同一个问题。手写桩、没有栈图的代码也保守处理。
  - `NAVI_STACKCONS=1` 退回保守平移；`NAVI_STACKCHECK=1` 列出搬完后仍指向旧栈的字。检查时发现的都是死值：函数入口的临时寄存器，和 Option 标记字里残留的字节——后者正是旧做法会改坏的"像地址的整数"。
  - 栈图的编码参考 Go 的 pclntab：
    - 底部缓冲区只记一个长度，上面的部分用位图；
    - 每个调用点 4 字节（返回偏移和 9 位掩码）；
    - 所有栈图放在一个块里，表项是 32 位偏移，没有逐函数的符号和重定位。
    产物约大 8–12%（编译器 7.66MB → 8.25MB，10 万行 27.0MB → 30.2MB）。
  - GC 扫栈也按栈图来（照 Go 的 scanframe）：
    - 停下的 G 记下仍然有效的帧指针，作为走帧的起点：上下文切换时存的；进入阻塞调用时存调用者的；STW 停在 morestack 里时存 morestack 自己的。
    - 用户代码的帧精确扫：类型是指针的槽，加上调用点掩码标出的寄存器。
    - std 的帧仍保守扫（栈图里的标志 2）。原因是 std 会把堆地址放进整数做运算，那可能是对象唯一的引用；这对应 Go "uintptr 不保活对象"的约定，只要求用户代码遵守。
    - 运行时、手写桩、G 停下时保存的寄存器都保守扫。
    - 所有测试（各线程数、GCVERIFY）、编译器自举（打开 GCVERIFY）、压力测试都通过；速度和内存不变。`NAVI_STACKCONS=1` 同时退回保守搬栈和保守扫栈。
  - 所有测试、自举定点、确定性、压力测试在精确模式下都通过。
  - 两个老问题已修（`NAVI_GCSTW=1` 下 `tests/run/goroutines` 偶发崩溃，4 线程时约七成；`NAVI_GCVERIFY=1` 下 `tests/run/gc` 偶发报"漏标"，约三分之一）。根因是同一个：`release_locks` 在 M 的调度记录 g0 上运行，却用 `Vec::new()` 做了 GC 分配，而收集器既不停 g0 也不扫 g0。现在改用固定数组，超过 64 把锁时用 C 内存。
    - 定位用的是新加的调试模式 `NAVI_GCPOISON=1`：释放的对象填 0xab；发现空闲对象被写过就报错；在 g0 上做 GC 分配也直接报错。
    - 停世界时也不再只等"状态是运行中"的 G：yield 和挂起都是先改状态再切走，期间 G 还在跑，现在凡是还挂在 M 上的 G 都要等。M 回到调度循环时先清 `m.cur` 再做收尾，因为收尾可能要等收集器手里的锁。
    - 修好后两项分别连跑 16 次和 30 次全过。
- match 补齐（对照 Rust）：
  - 切片模式里 `..` 前的绑定（`[a, rest @ ..]`、`[first, mid @ .., last]`）原来会崩，现在绑定成切片；按值的数组绑定也支持。
  - `if let` / `while let` 支持 let 链：`if let Some(x) = a && let Some(y) = b && x < y`。不含 let 的条件照旧生成，MIR 与 stage0 一致。
  - 不可达分支警告：编译器有了警告（`diag::Error.warning`），只有错误才让构建失败；`tests/run` 里用 `// warn: 行:列 消息` 检查。i128/u128 的字面量和区间原来按 0 宽的值域算，会误判；现在当作不透明（不参与覆盖），和字符串一样。
- 解构赋值（同 Rust）：`(a, b) = (b, a)`、`P { x, y: v[i], .. } = p`、`W(a, _) = w`、`[c, .., d] = arr`。原来能编译过，但什么都不赋值。parser 照 Rust 改写成 `{ let ($d0, $d1) = e; a = $d0; b = $d1; }`。顺带修了 `1 = 2` 这类非位置的赋值不报错（现在报 "invalid left-hand side of assignment"）；`tests/run` 加了 `// error: 行:列 消息`，用来检查编译应当失败的用例。
- 其他平台（为删掉 stage0 做准备）：navic 现在支持 stage0 的全部 5 个目标（`--target` 或 `NAVI_TARGET`）。
  - amd64 后端（`backend/amd64.navi`）：
    - 寄存器：G 寄存器放 r14（同 Go），保存寄存器只有 rbx、r12 两个，因为 amd64 只有 16 个通用寄存器。r9、rdx、xmm14、xmm15 是暗中使用的临时寄存器。
    - 运行时例程（morestack、上下文切换、setjmp）的保存槽位与 arm64 相同，所以栈遍历、搬栈和 morestack 协议是两种架构共用的。
    - 栈图里调用的返回偏移按指令单位记录：arm64 是 4 字节，amd64 是 1 字节（`TargetConv.code_unit`，运行时里是 `CODE_UNIT`）。
    - C 调用支持 System V 和 Windows x64 两种约定，包括栈上参数、Windows 的 32 字节影子区，以及 System V 可变参数要求的 al。
    - 有符号除以 -1 不会触发 idiv 的异常：商回绕，余数为 0。
  - macOS x64：自研 Mach-O 链接器也能链接 x86-64（跳板是 `jmp [rip+got]`），不需要系统工具链。
    - 在 Rosetta 下，全部测试在各种模式（线程数、GCVERIFY、GCSTW、GCPOISON）下都通过。
    - x64 版 navic 编译自身能到定点，交叉编译出的 arm64 产物与 arm64 版 navic 编译的逐字节相同。
  - Linux：有自研的 ELF 链接器（`elflink.navi`，同 Go 的内部链接），不需要 C 工具链。
    - 输出是动态加载 libc 的 PIE：导入函数经 GOT 加跳板调用，GOT 在装载时一次绑好（BIND_NOW）；数据里的指针用 RELATIVE 重定位；`_start` 调 `__libc_start_main`；带 DT_HASH，并带 .symtab 和 DWARF 供调试器用。
    - `NAVI_LINKER=cc` 还能改回系统 cc，`-c` 照样生成 ELF 目标文件。
    - arm64 的 ldr 低 12 位用单独的重定位类型（R_AARCH64_LDST64_ABS_LO12_NC）。
    - linux-arm64 的原子操作用 LL/SC 循环，因为 ARMv8.0 的板子（如树莓派 4）没有 LSE。`-d llsc` 可以在 macOS 上试这种写法。（2026-12-02 起照 Go：linux-arm64 的原子操作先看运行时启动时检测的 `std::rt::native::LSE`（`getauxval(AT_HWCAP)` 的 HWCAP_ATOMICS），有 LSE 用 `casal`/`ldaddal`，没有再走 LL/SC 循环，每次多三条指令；`-d lsedyn` 在 macOS 上也生成这种代码来测。）
    - 在本机的 Android arm64 模拟器上验证过（Linux 内核加 bionic）。`NAVI_ELF_LIBC=bionic` 会换成 bionic 的动态链接器、libc.so 和 `__libc_init`，这样 navic 链接出的程序可以直接在模拟器上运行。
    - 结果：全部测试在各种模式下都通过；navic 在模拟器上链接自身，产物与 mac 上的逐字节相同。用的脚本是 `tools/androidtest.sh`，加 `ANDROID_LINK=ndk` 则改用 NDK 的 clang 链接。
    - linux-x64 只做了静态检查（llvm-readelf/objdump），没有运行。
  - Windows：有自研的 PE 链接器（`pelink.navi`），不需要 C 工具链。
    - 输出是 PE32+，支持 ASLR（带 .reloc 基址重定位）。Win32 API（首字母大写的函数）从 kernel32.dll 导入，C 库函数从 ucrtbase.dll 导入，都经导入地址表跳板调用。
    - 不带 CRT 启动代码：入口向 ucrtbase 要 argc、argv（`_configure_narrow_argv`、`__p___argc`、`__p___argv`），然后调 main 并 exit。
    - `-c` 生成 COFF 目标文件（`NAVI_LINKER=cc` 时由 clang 链接）。
    - 重定位超过 65535 条时用 IMAGE_SCN_LNK_NRELOC_OVFL。
    - 运行时的线程和锁加了一层抽象：pthread，或 Windows 的 SRWLOCK、CONDITION_VARIABLE、CreateThread、SwitchToThread、GetSystemInfo。
    - navic 在 Windows 上运行要用的也补上了：缓存目录用 LOCALAPPDATA，输出加 `.exe`，PATH 用 `;` 分隔，不调 chmod。
    - COFF 用 NDK 的 lld-link 加上 llvm-dlltool 生成的导入库链接过 hello 和 navic 自身；PE 用 llvm-readobj/objdump 检查过导入表、基址重定位和入口。都没有运行。
- 修了一个偶发死锁（表现为测试卡住，CPU 空转）。
  - 现象：一个 G 拿着运行时锁，却在 `exit_blocked` 里永远等下去，其他线程都在等这把锁。用 lldb 读出这个 G 的 `sys` 是"运行中"。
  - 原因：G 在 `enter_blocked` 之后、真正阻塞之前，又进了一个 navi 函数的序言（比如锁的封装函数）。这时收集器正好在停世界，栈界限是毒化过的，于是进了 morestack。morestack 的停世界分支把 `sys` 改成"已停"、再改成"运行中"，盖掉了"阻塞/已认领"。
  - 修复：morestack 只在 `sys` 为"运行中"时才参与停世界；阻塞窗口里的 G 只等停世界结束，不改状态。`exit_blocked` 遇到"认领"以外的状态时直接报 fatal，不再空等。
- 修了 16 线程编译时约 5% 的崩溃（表现为 panic 或段错误，有时报 grow 里减法溢出）。
  - 定位：关掉并发标记，崩溃率不变；改用保守搬栈（`NAVI_STACKCONS=1`），崩溃消失。新加了调试模式 `NAVI_STACKMOVE=1`：spawn 出来的 G 每次进 morestack 都搬栈，并把栈界限设在当前位置附近，几乎每加深一层调用就搬一次。
  - 在这个模式下，单线程和 4 线程都正常，16 线程每次都崩，说明不是栈图写错了。在 lldb 里看到：morestack 存的 `entry_sp` 落在旧栈里，而 G 实际运行在新栈上；还有一次 `release_os` 把自己正在用的栈释放掉了。
  - 原因：morestack 的桩把栈界限清零，让 morestack 内部调用的函数通过序言检查。但收集器停世界时会把每个运行中的 G 的界限设成最大值，包括正在 morestack 里的 G。于是 grow、move_frames 等函数的序言又进了 morestack。内层的桩覆盖了外层正在用的 `entry_sp` 和 `need`，内层的 morestack 还可能释放旧栈、重复搬栈。
  - 修复：G 的第五个字 `ms_depth` 记录 morestack 的嵌套深度，由桩维护。只有最外层的桩记录 SP 和 need（need 改为放在 I1 里传给桩，函数的溢出路径不再直接写 G）。内层 morestack 直接返回 0；外层结束时如果正在停世界，会重新毒化界限，让 G 在下一个序言处停下。
  - 另外加了两个检查：搬栈时 SP 不在 G 的栈里就报错并打印现场；同一个 G 被两个 M 同时调度也会报错（`running_on`）。
  - 同类的两个问题，在 `NAVI_GCSTW=1 NAVI_STACKMOVE=1` 加 16 线程下暴露出来（约 1/20 的数据损坏）：
    - G 在 `enter_blocked` 之后、真正阻塞之前进了 morestack 并搬了栈。它为收集器保存的 SP/FP 还指着旧栈，收集器扫的是旧栈，漏掉了活对象。而且它搬栈时状态还是"阻塞"，收集器可以同时认领它、扫它的栈。现在这种 G 在 morestack 里先回到"运行中"（被认领就等），搬完把保存的 SP/FP 按搬动距离修正，再回到"阻塞"。
    - 停在 morestack 里的 G，收集器从 morestack 的帧往上扫。桩压的帧记录返回到正在进入的函数里，于是调用者的帧被套上了这个函数的栈图，调用者的指针槽被漏扫。现在 morestack 停下时，把给收集器的 FP 设成 call_morestack 压的那条记录。下面的部分保守地扫，上面从调用者开始按各自的栈图扫（和 move_frames 的处理一致）。
    - 发起停世界的收集器自己进了 morestack（栈要增长，或者压力模式下的界限）时，被当成普通 G 停下，自己等自己。现在记下发起者（`STW_OWNER`），morestack 不会让它停自己。
    - 收集器的栈在停世界期间搬了家：它先取了自己的 SP/FP，再调函数取栈顶，这个调用触发了栈增长，结果扫描范围横跨新旧两个栈，越界读。Go 让收集器在系统栈上运行；navi 改成停世界前先留出 256KB 的栈余量（`stack_headroom`）。停世界期间收集器的栈不再搬（压力模式也不搬），真需要增长就报 fatal，不再悄悄出错。
  - 修完以后，16 线程编译 navic 在各种模式下共 150 次，0 次崩溃（修之前普通模式约 5%，压力模式每次都崩）。
  - `tools/navictest.sh` 给每个测试程序 5 分钟超时，卡住算失败，不会再让整套测试挂住。压力模式只在已用栈不到 256KB 时生效，否则深递归会让拷贝量变成平方级。
- std 的文档（2026-11-26）：先用 `navi fmt` 格式化整个 std（修了 fmt 打乱 `quote` 模板、单独格式化模块文件时找错子模块的问题），再照 Rust std 的格式补齐文档：公开 API 5435 项全部有文档（原来 33%），68.5% 带例子（原来 1.2%），3795 个文档测试由 `tools/test.sh` 跑。数字类型的文档由 `tools/numdocs.py` 按类型生成。为此 `navi doc` 加了 `--show-coverage`（照 rustdoc）和 `--show-missing`，doctest 在收集时按名字过滤（照 rustdoc 各自编译，一个坏例子不连累别的）、跳过别的操作系统的模块；修了 lib/std 作为项目时 std 被加载两份（MIR 崩溃）以及它和 std 符号名不同（复用缓存时链接失败）。
- 链接时删掉没人调用的 dyn 方法（2026-11-25，照 Go 链接器的 R_USEIFACEMETHOD）：codegen 在每个经 vtable 调用的地方记一个不占字节的重定位 `obj::DYN_USE`（方法的稳定名字 `codegen::dyn_key`），vtable 的每个槽位记 `obj::DYN_SLOT`；`crate::merge` 的可达性分析里槽位是弱引用，只有某个可达的函数经 dyn 调用过这个方法，槽位才拉进它的实现，其余槽位留 0。示例程序里一个没人调用的 dyn 方法带进来的 json 等代码去掉后小了 59KB；编译器自身几乎只用泛型，只小了 1KB。`-d nostrip` 照旧全留。
- navi 自己的命令行改用 std::cli 的派生（2026-11-25，`compiler/src/cli.navi`）：`#[derive(Parser)]` 的 `Cli` 加各子命令的 `Args`，构建相关的公共参数 flatten 共用；帮助、拼错子命令的提示、未知参数的报错都是 clap 的格式；调试用的命令是隐藏子命令。参数照 cargo 改成双横线：`--timeout`、`--timings`（原来 Go 风格的 `-timeout`、`-timings` 不再认）；`-d` 仍在解析前取出，现在可以写在子命令之前。为此 std::cli 加了 `Arg::last`（只接 `--` 之后的参数）、`Command::hide`、`Command::trailing_var_arg`，派生认 `#[arg(last, allow_hyphen_values)]`、`#[command(hide, trailing_var_arg)]`。
- navi doc 和文档测试（2026-11-25，docs/doc.md）：`navi doc [--open] [--no-deps] [-p name] [-o dir]` 照 rustdoc 生成本 crate、依赖和 std 的 HTML 文档到 `target/doc`：模块页（各类条目的列表和摘要）、条目页（声明里每个类型都链到它的页面、字段、变体、trait 的关联项和方法、固有 impl 和 trait impl、实现者）、原始类型页（std 里对 str、i32 等的 impl）、侧栏、搜索（search-index.js，离线可用）、深色主题。只能经 `pub use` 到达的条目内联到重导出处，其余列在 Re-exports；`#[doc(hidden)]`。Markdown 照 pulldown-cmark（表格、删除线），intra-doc 链接照 Rust（`` [`Name`] ``、`[Name]`、`[文字](路径)`、`Type::member`、`crate`/`self`/`super`/`Self`、其他 crate），解析不了的给警告。文档测试：`navi test` 跑库的文档里的代码块（`ignore`、`no_run`、`should_panic`、`compile_fail`、`# ` 隐藏行、`fn main` 写法），`--doc` 只跑它们。带 std 一共约 1200 页，0.6 秒；生成的 39991 个链接都指向存在的文件和锚点。
- HTTP/2（2026-11-25，docs/http2.md）：照 Go 的做法放在 `std::http` 里面，API 不变，`Version::HTTP_2`。`std::http::hpack`（RFC 7541，照 Go 的 hpack 包；Huffman 码表取自 Go 的表，按规范 Huffman 码解码），RFC 7541 附录 C 的例子双向对照。服务端：TLS 上 ALPN 选中 h2 时说 HTTP/2（没设 ALPN 的 acceptor 自动提供 h2 和 http/1.1），明文由 `Protocols::unencrypted_http2`（照 Go 1.24 的 `http.Protocols`）按先验知识识别前言；客户端：https 用 ALPN 提供 h2，`http2_prior_knowledge`、`http1_only`（照 reqwest），每个主机一条连接同时承载所有请求，被拒的流换新连接重发。实现照 Go 的 serverConn/ClientConn：每条连接一个读 G、一个写 G（只有它写，帧按排队顺序写出，读 G 不会因为对端不读而卡住），流和连接两级流控，SETTINGS、PING、RST_STREAM、GOAWAY、空闲超时、请求超时；请求按 RFC 9113 8.3 检查。TLS 读方向回应 KeyUpdate 时也要写，所以握手后的写加了锁（同 Go 的 Conn.out）。验证：curl --http2 和 Go 的客户端测 navi 服务端（200 个并发流、各 20 MB 上传下载），navi 客户端测 Go 服务端；`tests/run/http2.navi` 包括手工构造帧测协议错误（GOAWAY、RST_STREAM 的错误码）。h2spec 没装上（取模块时校验和服务器连不上）。
- TLS 1.2 会话恢复（2026-11-25）：RFC 5077 的 session ticket，照 Go：服务端对带 session_ticket 扩展的客户端回空扩展，完整握手在 change_cipher_spec 前发 NewSessionTicket；收到能打开的 1.2 ticket（套件客户端提供、证书类型对得上，扩展主密钥规则同 Go，未过期、符合客户端证书要求）就走简短握手（回显会话 ID，服务端先 Finished）。客户端开了缓存才发这个扩展（录制回放的测试不受影响），服务端回显会话 ID 即视为恢复。和 Go 双向对测：两个版本、带不带客户端证书，第二次起都恢复。
- TLS 1.3 会话恢复（2026-11-25）：照 Go：服务端每次握手后发一个 NewSessionTicket（会话密封在 ticket 里：AES-256-GCM，密钥每个 acceptor 随机；含 PSK、套件、时间、客户端证书），收到 pre_shared_key 时按 Go 的 checkForResumption 挑第一个能打开、哈希相同、未过期、符合客户端证书要求的 ticket，校验 binder，跳过证书和签名；客户端 `session_cache(n)` 开启后保存 ticket（按服务器名的 LRU），发 ClientHello 时带上（HelloRetryRequest 后重算 binder，哈希不同就不带），服务端接受时用 PSK 进入密钥计划。`TlsStream::did_resume()`。和 Go 双向对测（/tmp/goref12：Go 服务端，含要求客户端证书的；Go 客户端带 ClientSessionCache 连 navi 服务端）：第二次起都恢复，客户端证书保留。
- TLS 和 X.509 支持 Ed25519（2026-11-25）：证书公钥、PKCS#8 私钥（RFC 8410）、证书签名，TLS 1.3 和 1.2 的签名方案 ed25519（0x0807，1.2 走 ECDHE-ECDSA 套件，同 Go），客户端证书也可以是 Ed25519。和 Go 双向对测通过（/tmp/goref11：Go 的 Ed25519 CA 和服务端，TLS 1.3、1.2、要求客户端证书；Go 客户端连 navi 服务端，带不带 Ed25519 客户端证书）。ClientHello 多了一个签名方案，`tests/run/tls.navi` 里回放用的 Go 服务端录制重新录了一遍。
- Ed25519（2026-11-25）：`crypto::ed25519`，API 照 ed25519-dalek，实现照 Go 的 crypto/ed25519：域用 X25519 的（加了 neg、equal、is_negative、Go 的 Pow22523 和 SqrtRatio），扩展坐标的完全公式，基点按 4 位窗口建表（常数时间查表），验签的 k·(−A) 用变时窗口，模 L 的标量用 crypto::nat。和 RFC 8032 的向量、Go 测试数据里的 128 组 SUPERCOP 向量、Go 生成的 300 组（120 组篡改）全部一致（公钥、签名逐字节相同，验签结论相同），Go 的 TestMalleability 也过。M4 上签名 38 µs、验签 59 µs（Go 14 / 28 µs）。顺带发现编译器的一个问题：`x[..] != *r`（`r: &[u8]`）能通过类型检查，后端却生成不了（未定大小的 place），先绕开。
- P-256 签名提速（2026-11-25）：模 n 的蒙哥马利乘法（`sc_mul`）和基点仿射表的常数时间查表（`select_affine`）在 arm64、amd64 上用汇编（`tools/genp256asm.py` 生成，模拟器对照，n 的各字和 −n⁻¹ 放在代码后的常量表里）；模 n 求逆和域求逆换成 Go 的加法链（P256OrdInverse 38 次乘法、p256Inverse 12 次乘法，原来是逐位平方乘）。另外双向对照了 Go：navi 签的 300 个签名 Go 都接受。M4 上 P-256 签名 34 → 21 µs、ECDH 46 → 44 µs、验签 74 → 61 µs（Go 16 / 27 / 36 µs）。
- P-256/P-384 换成 Go 的点公式（2026-11-25）：完全加法公式（RCB16，倍点 10M+3S 加约 20 次加减）换成 Go 的 P-256 汇编用的 Jacobian 公式（倍点 4M+4S，加法 12M+4S 并报告两点相等时改用倍点，基点用混合加法 8M+3S），点乘照 Go 的 p256ScalarMult 用带符号 5 位窗口（Booth 编码），基点表在第一次使用时算成仿射坐标（一次求逆）。和 Go 的 crypto/ecdh 对照了 1102 组（两条曲线的 k·G 和 k·Q，k 取 1–40、n−1…n−40、(n±1)/2、2 的各次幂和随机数），验签对照 600 个 Go 签名（含篡改的），x64 下也一样。M4 上 P-256 ECDH 83 → 46 µs、验签 111 → 74 µs，P-384 验签 456 → 296 µs（Go 331 µs）。签名没变（34 µs，主要是模 n 求逆，仍是通用代码）。
- X25519 照 Go 原地计算（2026-11-25）：域运算改成 `set_mul(&mut self, a, b)` 这样把结果写进 self（同 Go 的 field.Element），梯子照 Go 的 x25519ScalarMult 用两个临时量原地更新。原来每次运算返回 40 字节的结构体（经调用方的结果缓冲区再拷一遍），梯子每步的指令数是 Go 的 4 倍。M4 上 60 → 25 µs（Go 23 µs）。
- 带进位加减（2026-11-25）：编译器支持 `u64::carrying_add`/`borrowing_sub`（同 Go 的 bits.Add64，见 docs/ssa.md），进位链生成 adds/adcs（x64 add/adc）。`tools/gennistec.py` 生成的域和标量运算、X25519 的列加法都改用它（进位从 u64 改成 bool）。M4 上 P-384 验签 679 → 515 µs（Go 330 µs），X25519 64 → 60 µs，P-256 签名 36 → 34 µs。X25519 剩下的差距不在进位：乘法的核心已和 Go 一样只剩 mul/umulh/adds/adcs，时间在点运算的调用和 40 字节结构体经内存传递上。
- RSA 提速（2026-11-25）：蒙哥马利乘法照 Go 的 bigmod（montgomeryMul）：每个字两遍 z += x·y（`add_mul_vvw`，arm64 照 Go 的 nat_arm64.s 一次四个字、两条进位链，但 Go 用了 x19–x21，这里重排到 x0–x17；amd64 用 mul，一次四个字），结果在 2n 个字的缓冲区的高半；乘法、幂运算原地进行，缓冲区复用，查表的表展平成一个数组。没有汇编的架构仍用 CIOS（也测过）。M4 上 2048 位签名 4.1 → 1.0 ms、验签 139 → 31 µs（Go 0.73 ms、22 µs）。
- X25519 的域运算照 Go 的 fe_generic.go 改写（2026-11-25）：上界已知的加法和乘法用 wrapping（原来每次加高位字、乘 19 都带溢出检查），小函数标 `#[inline(always)]`，不再复制分量数组，平方用专门的公式（15 次乘法，原来 25 次）。M4 上 132 → 64 µs（Go 23 µs，同样是纯 Go 代码，差距在编译器：进位用比较模拟、没有 adc）。
- AES-GCM 提速（2026-11-25）：arm64 上照 Go 的 gcm_arm64.s 一次处理八块：计数器模式的八个块交错过每一轮（隐藏 AES 单元的延迟），GHASH 用每个密钥预先算好的 H 到 H^8 把八块的 Karatsuba 积累加起来、只约简一次；尾部仍一次一块。和软件路径对照了 942 组（AES-128/192/256，长度 0 到 700，带 AAD）。M4 上 16 KB 加密 2.0 → 6.5 GB/s（Go 9 GB/s，它把 AES 和 GHASH 交错在同一个循环里）。amd64 上计数器模式也改成一次八块（计数器块按字节反序放在寄存器里，pshufb 加 paddd 递增，不经内存；轮密钥每轮从内存读，xmm 寄存器只有 16 个），Rosetta 下 0.6 → 1.8 GB/s；amd64 的 GHASH 仍一次一块（只读表里的 H）。
- ChaCha20-Poly1305 提速（2026-11-25）：ChaCha20 在 arm64 上用 NEON 一次算四块（照 Go 的 chacha_arm64.s，轮函数由 Go 的代码逐条翻译），amd64 上用 SSE2 一次算一块（只有 16 个 xmm 寄存器）；Poly1305 改成 64 位分量（照 Go 的 sum_generic.go），分块循环在两个架构上是汇编（进位指令）。汇编器加了 zip1/zip2/uzp/trn 和 tbl。和 Python 写的参考实现对照了 322 组随机输入（长度 0 到 1100，计数器跨过 2^32），x64 在 Rosetta 下也对照过。M4 上 16 KB 加密 81 MB/s → 约 1.3 GB/s（Go 1.25 GB/s）；单独看 ChaCha20 62 MB/s → 1.8 GB/s，Poly1305 0.7 → 1.9 GB/s。
- P-256 的域运算用汇编（2026-11-25）：照 Go 的 p256_asm_*.s，`fe_mul`、`fe_sqr`、`fe_add`、`fe_sub` 和常数时间查表 `select_point` 在 arm64 和 amd64 上是汇编，由 `tools/genp256asm.py` 生成（`check` 在一个小模拟器上逐条执行，和 Python 的大整数对照，边界值加两万组随机数），`gennistec.py` 在这两个架构上声明成 `#[asm]`，其他架构仍用生成的 navi 代码。arm64 汇编器加了 adc/adcs/sbc/sbcs、umulh/smulh、cset/csetm。同时修了逃逸分析：汇编和 C 函数的摘要假定结果可能指向参数，结果是不含指针的类型（整数、浮点和它们的元组、数组）时这个假定不成立，原来点加法里传给 `fe_mul` 的临时变量因此都被放到了堆上。M4 上 P-256 ECDH 0.21 → 0.08 ms，签名 0.08 → 0.036 ms，验签 0.28 → 0.11 ms（Go 0.028 / 0.016 / 0.038 ms）。
- RSA 签名用 CRT（13 → 4.3 ms）；SHA-256 用 arm64 的 SHA2 指令和 x86 的 SHA 扩展（汇编器加了 sha256h/h2/su0/su1、sha256rnds2/msg1/msg2、pblendw，编码和 clang 对照），M4 上 156 MB/s → 2.8 GB/s（Go 2.0 GB/s）。（2026-11-25）
- P-256/P-384 重写（2026-11-25）：照 Go 的 nistec 由 `tools/gennistec.py` 生成每条曲线的专用代码（`crypto::nistec_p256`/`nistec_p384`：`[u64; 4]`/`[u64; 6]` 上展开的蒙哥马利乘法、模 n 的标量运算、RCB16 加法和倍点公式、4 位窗口常数时间查表、延迟计算的基点倍数表），ECDSA 签名和验签也在里面。P-256 ECDH 4.7 ms → 0.2 ms，签名 4.8 → 0.08 ms，验签 4.1 → 0.26 ms，P-384 验签 7.4 → 0.66 ms。
- 编译器优化（2026-11-25）：SSA 加了常量折叠（常量下标的越界检查随之去掉，常量下标变成固定偏移）和块合并（同 Go 的 fuse）；MIR 内联上限从 6 条语句、3 个块放宽到 16 条、5 个块，局部变量之间的简单拷贝不计（X25519 快 4.5 倍、RSA 快 2.2 倍、SHA-256 快 2.5 倍，编译器自身快约 9%，编译时间不变，代码多 8%）；跨 crate 内联照 Rust 的 `#[inline]`（docs/crates.md）。实验过关掉溢出检查（Rust release 的语义）：加密只快 0～7%、编译器快 2～3%，所以维持一种编译模式。
- 客户端证书（2026-11-25）：客户端 `TlsConnectorBuilder::identity`，服务端 `client_auth(ClientAuth)`（Go 的五种模式）和 `add_client_ca`，TLS 1.3 和 1.2 都有；和 Go 双向对测通过，`tests/run/tls_server.navi` 覆盖每种模式。同时把标准库里只读的 `&Vec<T>` 参数改成 `&[T]`、只改元素的 `&mut Vec<T>` 改成 `&mut [T]`（同 clippy 的 ptr_arg；trait 规定的和 Rust 公共 API 里本来就是 Vec 的不动）。
- 加密性能（2026-11-25 实测，M4，对比 Go 1.26）：AES-128-GCM 慢 2.5 倍，SHA-256 慢 30 倍，ChaCha20-Poly1305 慢 23 倍，X25519 慢 25 倍，P-256 慢 180～480 倍，P-384 验签慢 39 倍，RSA-2048 签名慢 40 倍、验签慢 15 倍。主要原因：P-256/P-384 用通用大数运算且每步分配、没有基点表；SHA-256 没用硬件指令；RSA 没用 CRT；ChaCha20 没有 SIMD。下一步优化。
- TLS 第五部分之二（2026-11-25）：TLS 服务端（`TlsAcceptor`、`Identity`，照 Go 的 handshake_server_tls13.go / handshake_server.go：TLS 1.3 含 HelloRetryRequest，TLS 1.2 的全部 ECDHE 套件，ALPN，SNI），`http::Server::tls` 和 `http::serve_tls`；客户端和服务端都支持 CBC 套件（AES-CBC + HMAC-SHA1，填充和 MAC 常数时间检查，同 Go）。为此加了签名：ECDSA（`SigningKey`）、RSA 私钥（PKCS#1 v1.5、PSS；私钥运算恒定时间），`x509::parse_pkcs8_private_key` 等。验证：Go 客户端对 navi 服务端 27 种配置加 HelloRetryRequest、curl 都通过；RSA PKCS#1 v1.5 签名和 Go 逐字节一致（`tests/run/crypto_sign.navi`）；`tests/run/tls_server.navi` 在本机用 navi 客户端测服务端的每个套件；CBC 也加进了 Go 服务器握手的回放。
- TLS 第五部分之一（2026-11-24）：TLS 1.2 客户端（照 Go 的 handshake_client.go：ECDHE，AES-GCM 和 ChaCha20-Poly1305，ECDSA 和 RSA 证书，PKCS#1 v1.5 和 PSS 签名，扩展主密钥，防降级检查，拒绝重协商）。`tests/run/tls.navi` 回放和 Go 1.26 服务器录下的 6 次握手（TLS 1.2 的各种套件和曲线、证书请求、ALPN，TLS 1.3 的 HelloRetryRequest），客户端写出的字节必须完全一致（测试钩子固定随机数）。baidu、badssl 的 TLS 1.2 站点都能连。
- TLS 第四部分（2026-11-24）：`std::tls`（API 照 native-tls，实现照 Go 的 crypto/tls 的 TLS 1.3 客户端：X25519，HelloRetryRequest 换 P-256/P-384，AES-GCM 和 ChaCha20-Poly1305，ECDSA 和 RSA-PSS 的 CertificateVerify，ALPN，KeyUpdate，出错时发告警），`std::http` 的客户端支持 https（连接池按 scheme 区分）。`tests/run/tls.navi` 按 RFC 8448 的握手记录逐字节对照；另外手工测过 Go 的 TLS 服务器（各种失败情形）和 github.com、google 等真实站点。
- TLS 第三部分（2026-11-24）：`std::pem`（pem crate）、`crypto::der`（同 Go 的 cryptobyte）、`crypto::x509`（同 Go 的 crypto/x509：解析、建链、主机名、有效期、CA 和路径长度、名称约束、扩展密钥用途、未知的关键扩展；系统根证书：macOS 和 Windows 用系统的验证器，同 Go；其他平台读 CA 文件，SSL_CERT_FILE/SSL_CERT_DIR）。`tests/run/crypto_x509.navi` 用 Go 1.26 生成证书和 40 个验证用例，结果和错误信息逐字一致。
  - 顺带修了一个编译器 bug：泛型实例组的符号只由函数和 shape 决定，但组里的代码还取决于哪些调用走字典槽、哪些是静态调用，而这由本 crate 里有哪些实例决定。两个 crate 各自编出同名、代码不同的组，链接器只留一份，于是 std 里 `Vec<IpAddr>` 的 `map(..).collect()` 用上了用户 crate 里 `Vec<Certificate>` 的代码（步长不对）。现在泛型组的符号和字典符号带上各调用点的槽号或静态目标（`assign_slots`）；tools/test.sh 加了两个 crate 的回归用例。自 NAVI_SPLIT 去掉、crate 总是分开编译以来就存在。
- TLS 第二部分（2026-11-24）：`crypto::x25519`、`crypto::nat`（蒙哥马利模运算）、`crypto::ec`（RCB16 完全加法公式）、`crypto::p256`/`p384`（ECDSA 验签、ECDH）、`crypto::rsa`（PKCS#1 v1.5 和 PSS 验签），对照 RFC 7748 和 Go 的 crypto/ecdh、crypto/ecdsa、crypto/rsa。为此加了内建函数 `mul_hi`（arm64 umulh、amd64 mul；`u64::widening_mul`；旧编译器调用 `rt::native::mul_hi`）：SSA 后端不支持 128 位整数，用 u128 的函数整个退回旧后端，P-256 验签 146 ms → 11 ms。
- TLS 第一部分（2026-11-24）：`crypto::aead`、`crypto::aes`（软件查表 + arm64 AES / x86 AES-NI 汇编）、`crypto::aes_gcm`（GHASH 软件为 BearSSL ctmul64，硬件为 PMULL/PCLMULQDQ 汇编；计数器模式也在汇编里）、`crypto::chacha20poly1305`、`crypto::hkdf`。测试对照 FIPS 197、RFC 5869 和 Go 的 crypto（含 x/crypto 的 chacha20poly1305）生成的 56 组向量（`tests/run/crypto_aead.navi`）。
- 汇编函数（2026-11-24，docs/asm.md）：`#[asm] fn` 声明加同目录的 `<模块>_arm64.s` / `<模块>_amd64.s`，编译器内置的汇编器（`compiler/src/asm`，arm64 GNU 语法、amd64 Intel 语法；通用指令和 AES、PMULL/PCLMULQDQ 等），按 navi 的调用约定调用；编码和 clang 对照（`tools/asmcheck.py`）。为 TLS 的 AES-GCM 加速做准备。
- 派生宏（2026-11-24，docs/derive.md）：内置派生改成生成源码；`std::serde` 照搬 serde，json、csv、http 改用它；去掉运行期反射；用户的派生宏（`#[derive_macro]`、`` quote`...` ``、`std::derive`、`FromAttrs`、`navi expand`、`TypeInfo::of`），宏 crate 编成宿主平台的小程序运行。
- 反射（照 Go 的 reflect，不需要标注；代替过程宏；2026-11-24 已去掉，改用派生和 serde，见 docs/derive.md）：
  - 内建函数 `type_desc::<T>()` 返回 T 的描述的地址。规划器为每个到达它的类型，以及这些类型各部分的类型（字段、变体、元素、map 的键和值）生成描述，按类型去重。泛型代码中 T 不同的实例共用代码时，描述放在字典的槽里（`Target.key` 带上类型参数）。
  - 描述有 12 个字，内容是：kind、大小、对齐、名字、元素、长度、字段或变体表、枚举的标记（整数标记或空指针 niche）、标志位，以及 HashMap 的 `ReflectMap` 虚表。
  - Vec、String、HashMap 的空值和类型参数无关，反射可以直接构造。Vec 加元素用 `Vec<u8>` 视图按字节做。只有 HashMap 的插入和遍历要用键的 Hash 和 Eq，所以描述里带它的 `ReflectMap` 虚表，复用了现有的虚表机制。
  - 含指针的值用运行时的拷贝函数复制，带写屏障。
  - 不用反射的程序，产物和以前逐字节相同。
  - `std::json` 和 `std::any::type_name` 都建在反射上。测试是 `tests/run/reflect`、`tests/run/json`。
- 没做的：
  - 函数粒度的增量缓存（需要序列化类型和 MIR）；现在只有整个构建的缓存。
  - 冷编译与 go build 持平（见上面的数字）。

## navic fmt（格式化工具）

- 用法：`navic fmt [--check] [--comment-width N] [路径...]`。路径是 crate 目录时从 `src/main.navi` / `src/lib.navi` 开始，是文件时从这个文件开始，都会顺着 `mod x;` 把子模块一起格式化（同 rustfmt）。不给路径时格式化当前目录的 crate。`--check` 只列出会变的文件和改动，有改动时退出码为 1。`navic fmt -` 从标准输入读、向标准输出写（只支持有 `/dev/stdin` 的系统）。
- 风格和 nightly rustfmt 用这份配置时一致（2026-11-27 起，师傅定的）：`edition = "2024"`、`newline_style = "unix"`、`normalize_comments`、`wrap_comments`、`format_code_in_doc_comments`、`imports_granularity = "Crate"`、`group_imports = "StdExternalCrate"`。其余是 rustfmt 的默认值：最大宽度 100，缩进 4 格，各种宽度阈值相同（参数列表 60、属性参数 70、结构体字面量 18、枚举结构体变体 35、链式调用 60、单行 if-else 50）；`mod x;` 按版本序排序；`loop`/`while`/`for` 后的分号去掉；块末尾的 `return`/`break`/`continue` 补上分号。
  - `use`：同一个 crate 的合并成一条（rustfmt 的 flatten/merge 算法），分成 std/core/alloc、外部 crate、`self`/`super`/`crate` 三组，组间空一行；函数体和文档例子里的 `use` 也一样。带属性或注释的 `use` 不合并。
  - 注释折行：超过注释宽度的 `//`、`///`、`//!` 在空格处折行，折下来的部分接到下一行（空行和列表项除外，标题、缩进的行、表格行也会被接上）；列表项整段重排，续行对齐到文字；带 URL 的行、表格行、`#` 开头的行不折；折点前不足 10 个字符时不折（rustfmt 的 MIN_STRING）。`// --- 小节 ---` 分隔行也按普通文字折，所以 std 和编译器里的分隔行都截到 80 列。注释宽度从行首算，默认 80，可以在 crate 的 `navi.toml` 里用 `[fmt]` 表的 `comment_width = N` 设置，命令行的 `--comment-width N` 优先。
  - 单独占行的 `/* */`（包括后面跟着语句、会被挪到单独一行的）变成 `//`（`/** */` 变成 `///`）；行尾和参数中间的 `/* */` 不动。rustfmt 在行尾注释下一行的块注释前会多插一行空的 `//`，同一行两个块注释时缩进错乱，这两处是 rustfmt 的毛病，不照做。
  - 文档注释里的 rust 代码块按代码格式化（包进 `fn main() {}`，宽度 100；有一行超过 100 就整块不动），`# ` 开头的隐藏行保留。
  - 属性：参数按函数调用的规则排（`#[cfg(not(any(...)))]` 太长时竖排），相邻的 `#[derive]` 合并成一个，属性之间的注释保留。
- 实现在 `compiler/src/fmt/`，按 rustfmt 的结构移植：Shape（首行剩余宽度和续行缩进）、lists（横排/竖排/混排，行尾注释对齐）、overflow（最后一个参数溢出到后面几行）、chains、closures、`choose_rhs`（赋值右边放同一行还是下一行）、matches、items（函数签名、结构体、枚举、impl、trait、where）、imports。
  - 复用编译器的 lexer 和 parser，编译路径不受影响。注释不在 AST 里：格式化器从 token 之间的空隙取出注释，再按位置放回。列表、块、条目之间、else 前后的注释都会被格式化；其他位置有注释的节点原样保留（rustfmt 也是这样）。
  - 节点只记录了起点，终点由 token 表算出（括号配对、泛型的 `<>`）。
  - 解构赋值被 parser 改写成了 let 块，格式化时识别出来，按原来的写法打印左边。
  - navi 特有的语法：`defer` 按语句处理；`select` 按 match 的规则处理；模板字符串和普通字符串一样原样保留（同 rustfmt 2024，单行字符串不受宽度限制）。
- 安全检查：格式化结果必须能重新解析，并且 AST dump（`syntax::dump`）与原文件一致；比较前两边都抹掉格式化允许的改动（use 和 mod 的顺序、use 树的形状、包住单个表达式的花括号、循环后和 return 处的分号、空语句、重复的括号）。不一致就报内部错误，文件保持不动。
- 验证：
  - 对照 nightly rustfmt 1.11（上面的配置）：std 和编译器里 rustfmt 能解析的 205 个文件（单行模板字符串换成等宽的普通字符串，`defer` 换成 `yield`），194 个逐字节相同；其余 11 个的差别都来自对照时的替换（注释里的 "yield"、字符串里的反引号）或 rustfmt 解析不了的文档例子（含 `defer`、`select`）。
  - 仓库的全部 `.navi` 文件都能格式化（按默认的注释宽度），通过安全检查，格式化两遍结果不变（只有一个故意写错语法的测试文件不能格式化）。
  - `tests/fmt/` 是格式化的测试用例（`x.navi` 格式化成 `x.out`，`x.out` 保持不变），由 `tools/test.sh` 运行，它也检查 `--check` 和 `comment_width` 的配置；`items`、`exprs`、`wrap`、`rustfmt` 几个用例与 nightly rustfmt 的输出相同。
  - std 和编译器都用 navi fmt 格式化过，`tools/test.sh` 检查它们保持格式化。
- 没做的：行尾注释的折行；链式调用中间、二元运算中间这些位置有注释时节点原样保留；配置文件（rustfmt.toml）。

## navic lsp（语言服务器）

- `navic lsp`：用标准输入输出说 LSP（JSON-RPC，`Content-Length` 分帧），全部用 navi 写，在编译器前端上实现，代码在 `compiler/src/lsp/`。
- 功能：
  - 诊断：打开、修改、保存时分析文档所在的 crate，发出编译器的错误和警告（范围是整个 token）；std 的不发。
  - 格式化：`textDocument/formatting` 调 `navic fmt`（注释宽度照 crate 的 navi.toml）。
  - 跳转到定义、类型定义、实现（trait 或类型的 impl；trait 方法的各个实现）；查找引用；同一文件里的高亮；重命名（含 prepareRename，只允许改本 crate 里定义的东西，结构体字面量和模式里的字段简写会改成 `x: new`）。
  - 悬停：定义的声明（照源码，到函数体为止）和它上面的 `///` 文档，模块的 `//!` 文档；局部变量和字段显示类型；基本类型。
  - 文档符号（层级：impl 和 trait 的条目、枚举变体、结构体字段）、工作区符号。
  - 补全：`值.` 列出字段和方法（固有 impl、trait impl 和 trait 的默认方法，引用会自动解引用）；`路径::` 列出模块成员、枚举变体、关联函数；否则列出当前函数里此前声明的局部变量、模块里的名字、prelude 和关键字。
  - 函数签名提示：当前实参高亮，方法调用跳过 self。
  - 类型内嵌提示：没写类型的 let、for、if let 绑定。
  - 折叠：括号块、连续的注释、连续的 use。语义高亮：关键字、字符串、数字、注释、标签，以及按解析结果分类的名字（模块、类型、结构体、枚举、trait、类型参数、变量、字段、枚举变体、函数、方法）。
- 实现：
  - 分析就是 `driver::check_specs`（解析、名字解析、类型检查，`cfg(test)` 打开），打开的文档通过 `cache::OVERLAY` 代替磁盘上的文件（`resolve` 读源文件时先查它）。连续的修改合并成一次分析：读消息的线程把消息放进通道，主循环一次取完再分析；请求要用到过期的分析时先重新分析。前端或请求崩溃（panic）时用 `catch_unwind` 接住，只回一个错误。
  - 文档所在的 crate：往上找最近的有 navi.toml、src/main.navi 或 src/lib.navi 的目录；文档不在这个 crate 的模块树里时当作单文件 crate。std 的位置：`$NAVI_STD`，否则往上找 `lib/std`，否则在 navic 旁边找。
  - `lsp/index.navi` 把一个文件里每个名字指向什么（定义、局部变量、字段、基本类型）记下来：路径用 `resolve::Info.paths`（前面的段按父定义的名字对应），方法调用和 `Vec::new` 这类类型相关的路径用类型检查的 callees，字段用接收者的类型，use 里的名字用模块的绑定。std 的函数体按需检查（`Info::body`）。跳转、引用、重命名、悬停、语义高亮、补全都用这个索引。
  - 内存：每份分析都带一整份 std，所以只留最近 4 个 crate 的分析，文档全部关闭的 crate 立即丢掉；GC 节奏改回默认（编译时是 200%）。
  - 速度（M 系列 Mac）：小 crate 一次分析约 70ms，编译器自己（约 4 万行，加 std）约 0.6s。
- 验证：
  - `tests/lsp/session.jsonl` 是录下的一次会话（每行一条消息，仓库路径写成 `@ROOT@`），覆盖上面的每个功能和一次带错误的编辑，`tools/navictest.sh` 把它喂给 `navic lsp` 并和 `tests/lsp/session.out` 比较。
  - 压力测试：仓库的 203 个文件逐个打开，每个文件请求语义高亮、符号、折叠、内嵌提示，并在随机的名字上请求悬停、跳转、补全、签名、高亮、引用，共 13175 次请求，没有错误；抽查的非关键字名字都有悬停结果。
- 编辑器配置（服务器命令都是 `navic lsp`，必要时设 `NAVI_STD`）：
  - Neovim：`vim.lsp.start({ name = "navic", cmd = { "navic", "lsp" }, root_dir = vim.fs.root(0, { "navi.toml", "src" }) })`，文件类型 `navi`。
  - Helix（languages.toml）：`[language-server.navic] command = "navic"` 和 `args = ["lsp"]`，再加一个 `[[language]] name = "navi"`、`file-types = ["navi"]`、`language-servers = ["navic"]`。
  - VS Code 需要一个通用 LSP 客户端扩展（仓库里没有带）。
- 没做的：代码操作（code actions）、调用层级；增量分析（每次都整个 crate 加 std 重新分析）；补全只认得局部变量、字段、方法调用结果这类接收者，泛型参数上的方法不补全。

## 标准库补全（对标 Go 的标准库，API 照 Rust std 和常用 crate）

- Rust std 补齐：集合（VecDeque、BTreeMap/BTreeSet、BinaryHeap）；str、slice、Iterator、Option、Result、char、数值类型的常用方法；fs、io（BufRead、Seek、Cursor、ErrorKind）、env、process（posix_spawn、管道）、std::os 扩展；sync（RwLock、Condvar、Once、OnceLock、LazyLock、Barrier）、原子类型、时间（SystemTime、sleep）。
- 运行时：定时器（最小堆，空闲的 M 睡到下一个定时器）；网络轮询器（kqueue/epoll，边沿触发，一个专门的 M）。
- 网络：std::net（地址、TcpListener/TcpStream/UdpSocket，阻塞只挂起绿色线程）、std::url（url crate，WHATWG 解析）、std::http（类型照 http crate，客户端照 reqwest::blocking，服务端每连接一个绿色线程，路由照 Go 1.22 的 ServeMux；没有 TLS）。Windows 上用 IOCP（同 Go）：socket 以重叠方式打开、关联到完成端口，读写、AcceptEx、ConnectEx 发起后挂起绿色线程，轮询线程从 `GetQueuedCompletionStatusEx` 取完成事件唤醒它；超时用 `CancelIoEx`。
- 照 crate 做的模块：regex（RE2 语义，Pike VM 加有界回溯）、rand（0.9，同一个种子的值和 crate 相同）、chrono、base64、hex、crypto（MD5、SHA-1、SHA-2、HMAC）、hash::{crc32, adler32}、compress（自己实现的 DEFLATE，flate2 的 API）、log（log 加 env_logger）、cli（clap 4 的 builder API）、csv。
- 验证方法：能拿到参照实现的都做了逐字对照——regex 对 Go 的 regexp（手写用例加 3600 个随机模式），rand、chrono、clap、csv 对本机缓存的 Rust crate，编码、哈希、压缩对 Python 的 hashlib/base64/zlib/gzip 和系统 gzip。和参照不同的地方都记在 spec/std-diff.md 第 9、10 节。
- 顺带修的编译器问题：
  - std 函数体是按需检查的，检查出的错误以前被丢掉（代码照样生成）。现在会报错，`NAVI_CHECK_STD=1` 检查 std 的全部函数体；完整验证在五个目标上都跑这一项。用它找出并修了 std 里十几处一直没报出来的类型错误。
  - trait 选择：嵌套约束的参数是未知变量时直接算作有歧义（rand 的自引用 impl 曾让检查指数爆炸）；投影在只有一个 impl 可匹配时直接用它（`for i in 0..3 { i as u8 }` 以前报错）。
  - 整数字面量：超过 64 位的 128 位字面量（以前静默变成 0）、`-128i8` 这类取负的字面量、超出类型范围的字面量报错；int128 降级漏掉转换之后的运算。
  - `x.clone()` 在 `x: &T` 或 `&mut T` 时克隆 T（以前 `&mut T` 克隆的是引用，std 里两次因此出错）；T 没有 Clone 时报错（比 Rust 对 `&T` 只给警告更严）。
  - 模板字符串的格式说明按原文处理（`${x:08x}` 以前报错）；单元结构体、常量可以按 `&mut` 借用为临时值；arm64 上 C 调用超过 8 个参数。
  - std：`RangeInclusive` 到类型最大值不再溢出、可以反向迭代，char 区间跳过代理区；`AsRef` 照 Rust 对引用通用实现。
- 已知的不足：
  - regex 的 Pike VM 和 compress 仍比 Go/C 慢很多。内联加强后，热点已经是 VM 和编码循环本身的代码质量（后端），见下一节。
  - 没有 TLS；Windows 上 fs/process 的 Unix 专有部分没有测试；Windows 上 ConnectEx 要先 bind（同 Go），4 分钟内关掉的出站连接超过约 16000 个会用尽临时端口。

## 内联加强（2026-11-18）

- 原因：内联器门槛是"3 个块、6 条语句"，而且排除了三类调用：
  - `#[track_caller]` 函数；
  - trait 方法调用。`v[i]` 是 `Index::index`，要到 plan 阶段才定到 impl；
  - 只含 `goto` 的空块和不可达块也算进大小。

  所以 `Vec` 下标从来没有被内联。
- 改动：
  - 新增 `mir/simplify.navi`：跳过空跳转块、单前驱的后继并入前驱、删掉不可达块。内联前后各跑一次。
  - 具体类型上的 trait 方法调用，先用 `resolve_method` 解析到 impl 方法再内联。默认方法、内建实现和动态派发不处理。
  - `#[track_caller]` 函数可以内联：复制的代码里所有位置都改成调用点，正好是它们要报告的位置。
  - `#[inline]` 的函数预算放宽到 24 条语句、6 个块。默认预算仍是 6/3：全局放大预算会让自举变慢 15% 到 60%，二进制涨到 17 到 22 MB。
  - std 里给 `Vec` 的 `index`/`index_mut`/`get`/`get_mut`/`push`/`pop`、切片的 `get`、`Option`/`Result` 的小方法标了 `#[inline]`；`Vec::push` 只在满了时才调用 `reserve`。
- 结果（release，M 系列 Mac）：

  | | 之前 | 之后 |
  |---|---|---|
  | regex 查找 / 捕获 | 488 / 705 ms | 约 405 / 595 ms |
  | 压缩 / 解压（级别 6，10 MB） | 443 / 142 ms | 约 284 / 112 ms |
  | 编译器自举 | 2.33 s | 2.31 s |
  | 二进制 | 12.1 MB | 13.4 MB |

- 剩下的时间在 regex VM 和 DEFLATE 循环本身：后端的寄存器分配和指令选择。
- 顺带修了两处：
  - 构建缓存的键加上输出文件名。以前会复用用别的名字链接的可执行文件，macOS 签名里的标识符就是那个旧名字。
  - `tools/navictest.sh` 检查 `// stderr:` 行（这些文本必须出现在标准错误里）。

## 后端优化与 SSA 后端（2026-11-18）

内联之后，regex 和 DEFLATE 剩下的时间都在后端生成的代码本身。这一轮分两步。

**第一步：在原有的 MIR 和后端上修补**（各自都做了全量验证，已合并到 main）：
- `mir/copyprop.navi`：复制传播和死赋值删除。只赋值一次、没被借用的局部变量，直接用它的值替换。
- 后端：算术和比较直接用寄存器里的操作数；断言（边界检查）和比较融合成 cmp + b.cond；arm64 上离 FP 超过 ±256 的帧槽改由 SP 寻址。
- 胖指针（切片、`&str`、`&dyn`）放进两个寄存器；元素地址用 base + index << k 一条指令算出。

| | 之前 | copyprop | 后端修补 | 胖指针 |
|---|---|---|---|---|
| regex 查找 / 捕获 | 395 / 558 ms | 304 / 444 | 243 / 343 | 226 / 329 |
| 压缩 / 解压 | 282 / 106 ms | 234 / 91 | 189 / 85 | 169 / 69 |
| 二进制 | 13.37 MB | 11.79 | 10.37 | 10.18 |

**第二步：照 Go 换成 SSA 后端**（设计和各阶段见 `docs/ssa.md`）。用户问"为什么不做 SSA"，随后决定整个后端换成 SSA。
- 实现：
  - `compiler/src/ssa/`：IR、支配树、校验器、CSE、简化版 prove、准备 pass、线性扫描寄存器分配；
  - `backend/ssagen.navi`：从 MIR 构造 SSA；
  - lower.navi 末尾：从 SSA 生成代码。
- 调用约定和 runtime 约定不变；内建函数、闭包、defer、C 调用经桥接区复用旧后端的 helper。
- 现在是唯一的后端：旧的逐语句翻译（及其寄存器分配）已经删除，arm64 和 x64 上所有函数都走 SSA。
- 全量验证全部通过：自举、selfcheck、确定性、5 个目标、arm64、x64（Rosetta）和 Android 上的各种压力模式。
- 运行速度（arm64，SSA 对比旧后端）：regex 查找 / 捕获 230/316 → 约 152/217 ms，压缩 167 → 约 128 ms，二进制 10.18 → 9.40 MB。`while i < v.len() { v[i] }` 这类循环的边界检查由 CSE 和分支事实消掉了。
- 编译速度：
  - SSA 构造、优化、寄存器分配都是新增的工作。一开始 10 万行冷编译从 2.68 s 变成 3.35 s（+25%）。
  - 照 Go 的 ssa.Cache 改造后，交替测 5 次的平均值是 2.76 s 对 2.90 s（+5%），改一个函数体后的重编译相同。具体做法：
    - 每个线程复用 Value 和 Block 对象以及寄存器分配的缓冲区；
    - CSE 的表改成数组；
    - 调用目标只解析一次；
    - 块末定义和支配树孩子改成扁平数组；
    - `Vec::resize` 先 reserve，对按位可复制的类型直接写入；
    - 切片迭代器的 `next` 标为 `#[inline]`。

    这些改动之前，SSA 路径约三分之一的时间花在 GC 写屏障和分配上。
  - `NAVI_SSATIME=1` 打印各阶段的 CPU 时间。
- 随后补完：
  - 块布局；
  - 循环不变量外提；
  - 浮点进 FP 寄存器（Mandelbrot 4.6 倍）；
  - CTX/RET/LOC 参与分配（x64 也有了可用寄存器）；
  - 基本类型上的内建比较和 clone 直接成为运算，加上第二轮内联和 `#[inline(always)]`（`for i in 0..n` 不再有调用）；
  - 聚合局部变量拆分（引用转发加构造器拆分；`for` 循环与 while 循环一样快）；
  - 删除旧后端（lower.navi 从 5100 行减到 3700 行）。
- 再后来：
  - 跳转线程化，拆分来自调用结果的局部变量，`for i in 0..v.len()` 的边界检查消失；
  - 归纳变量的下界和不等式事实，`v[i - 1]` 这类下标的边界检查也消失；
  - 直接调用的寄存器传参（regex 约快 10%）。
- C 调用（FFI），照 Go 的 cgo：
  - 调用 `extern "C"` 函数期间，绿色线程算作"阻塞"（`enter_c`/`exit_blocked`，由 MIR 包在调用两边），GC 不等它返回。原来 C 里阻塞 2 秒，其他线程跟着停 1.9 秒，现在是 0。
  - 按阻塞处理的调用切到系统线程的调度栈上运行（`call_c` 的 sys，`G.c_stack`/`G.c_sp`），不再受绿色线程栈底 32KB 的限制。标了 `#[nonblocking]` 的不包、不切栈：每次约 1.4 ns，按阻塞处理的约 12 ns（arm64，单线程）。std 里会阻塞的函数（read、write、open、waitpid、poll、getaddrinfo 等）单独声明，其余都标 `#[nonblocking]`。
  - C 回调 navi：有函数体的 `extern "C" fn` 多生成一个 C 入口（`sym.c`，`Machine::c_callback`），它的值就是这个入口。入口经线程局部变量（pthread key / TlsAlloc，`_navi_tls_key`）找到 M，在 M 的回调 G 上运行（`cb_enter`/`cb_exit`，回调 G 在第一次阻塞调用时创建；回调里再调 C、C 再回调时用下一层）。发起调用的 G 一直阻塞、栈不动，所以回调里栈可以增长和搬动。回调里等待锁或 channel 时系统线程睡眠（`stop_callback`，同 Go 回调期间锁定线程）。
  - 监控线程（`sysmon`，第一次 spawn 时启动）：某个 M 的 G 阻塞了一整个检查周期（20µs 起，空闲时退到 10ms）又有活要干，就让另一个 M 接手（`retaken`，`NRETAKEN`）；它回来后，运行中的 M 超出上限时，`find_runnable` 让一个去空闲。`NAVI_MAXPROCS=1` 时阻塞的 C 调用也不再卡住其他线程。
  - 测试：`tests/run/c_blocking`、`tests/run/c_callback`（qsort 回调里分配和 GC、栈增长、嵌套回调、浮点、回调里等待其他线程、8 个线程同时回调），arm64 各种压力模式和 x64 都通过。
- `#[link(name, kind = "dylib" | "framework")]`：`extern` 块的函数从指定的动态库导入（resolve 记在 `Def.link`，目标文件记在 `Object.libs`，`obj::lib_file` 把名字换成各平台的文件）。Mach-O 每个库一条 LC_LOAD_DYLIB、按库序号绑定；ELF 加 DT_NEEDED；PE 每个 DLL 一个导入目录。`kind = "static"` 报错：navi 不链接外来的目标代码，所以从不需要系统链接器（spec 1.16）。`NAVI_LINKER=cc` 时作为 `-l`、`-framework` 传下去。macOS 上 libz 和 CoreFoundation 在 arm64、x64、cc 三条路上都验证过；Linux 和 Windows 的产物用 llvm-readobj 检查过 DT_NEEDED 和导入表。
- 构建缓存的淘汰（同 Go）：5 天没用过的条目删掉；写入缓存的构建最多一天清理一次（`trim.txt` 记上次的时间）；命中时把条目标为刚用过（最多一小时一次）。原来缓存只增不减，这几天的压测把它涨到了 15GB。
- 编译器的偶发死锁（`all goroutines are asleep`），已修：
  - 原因：类型查询的可重入锁把持有者记在 `Option<ThreadId>` 里，不加同步地读写。刚释放锁的线程可能读到下一个持有者写了一半的值（新的 Some 标签加上自己的旧 id），以为自己持有锁而跳过加锁，之后再替真正的持有者解锁，所有工作线程于是都等在锁上。现在持有者是一个原子字（`ThreadId::as_u64`）。
  - 在 GitHub CI 的 macos-x64 机器上出现了两次，靠下面的 goroutine 现场打印定位。
  - 之前的复现尝试：用 main 和当前编译器各编译约 1360 次，带诊断的编译器 5 路并行又编译 6450 次（其中 2580 次与出事时配置相同：x64 目标、`NAVI_MAXPROCS=4`），模拟 `par_for` 的调度器压测程序 9000 次，都没有复现。
  - 读过 channel、select、Mutex、wait list、空闲 M 管理和 STW，没找到丢唤醒的路径。
  - 现在 runtime 在死锁时会列出每个没结束的 G 和它各帧的返回地址（同 Go 列出 goroutine），`tools/symbolize.py 程序 < 输出` 可以换成函数名；下次出现时有现场可查。
- GitHub Actions（github.com/sunli829/navi-lang）：
  - linux-x64、linux-arm64、macos-arm64、macos-x64 上从 stage0 自举到定点，再在四种运行时模式下跑 golden 测试，全部通过。顺带修了 glibc 的 `cbrt` 不精确（改成 navi 自己算）和多个定时器同时到期时的唤醒顺序。
  - Windows 上用交叉编译的 `navic.exe` 跑测试，全部通过（CI 失败时用 cdb 打印崩溃现场，`NAVI_LINKMAP` 让 PE 链接器写出符号地址）。修过的：C 返回值窄于寄存器时的扩展；amd64 在 Windows 上大于 4KB 的栈帧逐页探测（静态变量的初始化跑在 OS 栈上，用到 crc32 的程序在 main 之前就崩溃）；fmt 和 lsp 读标准输入不再用 `/dev/stdin`，lsp 认得 `file:///C:/...`；`.gitattributes` 固定 LF（Windows runner 默认 autocrlf，逐字节比较的测试都失败）。Windows 上的网络用 IOCP 实现，`net`、`http` 也通过（1000 个同时挂起的连接只用 9 个 OS 线程）；顺带查出轮询线程的一个老问题（Unix 也有）：它传给内核的缓冲区是局部变量，逃逸分析给了堆单元，分配在没有 GC 根的调度器记录上，被回收复用后内核和轮询线程还在写（Windows 上用 64KB 的 Op、GC 频繁时必现），现在是静态变量；`env_process`、`fs_ops`（Unix 专有的 API）在 Windows 上跳过（`// skip: windows`）。顺带修了解析器：`fn` 的名字写成关键字（如 `fn select(...)`）时报错后跳过它，不再把参数解析错位、让后面的阶段死循环。
- 删掉了 stage0（Go 写的原型编译器）和所有 Go 代码：`internal/`、`cmd/`、`go.mod`、`stdlib.go`，生成器 `tools/gennum`、`tools/genregex`（它们生成的 std 文件改为手工维护），编译速度基准 `bench/` 和 `tools/bench.sh`（拿 `go build` 作对照），`tools/selfcheck.sh`（拿 navic 和 stage0 的输出对照）。
  - 自举从上一个 release 开始（`tools/bootstrap.sh`，`tools/bootstrap-version`）；规则同 Go：编译器和 std 只能使用那个 release 支持的功能。
  - std 里给 stage0 的 `#[cfg(not(feature = "navic"))]` 分支和 `#[cfg(feature = "navic")]` 标记都去掉了（约 1200 行），编译器里的 `NAVI_STAGE0` 模式（模仿 stage0 的编号，用来对照输出）也去掉了；`feature = "..."` 现在一律为假。
  - 原来由 Go 测试驱动的前端用例改由 `tools/navictest.sh` 跑：`tests/syntax` 要能解析，`tests/resolve`、`tests/types`、`tests/check` 的 `ok`/`sigs` 没有错误、`err` 的错误和 `// error:` 标注一一对应（`// type:`、`// sig:` 这两种更细的断言没有沿用）。测试里的 `// stage0: skip`、`// interp: skip` 标记去掉了。
- v0.0.2 进行中：
  - `navic` 改名为 `navi`（`tools/navictest.sh` 改为 `tools/test.sh`；`tools/bootstrap.sh` 仍认得 v0.0.1 包里的 `bin/navic`）。
  - 依赖（`compiler/src/deps.navi`，spec 1.10）：`navi.toml` 的 `[dependencies]`，本地路径或 git（tag、rev 或默认分支），以源码编译；同一仓库的不同版本并存（选择同 Cargo），第二个版本命名为 `名字@版本`，类型名相同而 crate 不同时报错信息带上 crate；`navi.lock` 记录 git 依赖的 commit，`navi update` 重新解析；检出在缓存的 `pkg/`（`NAVI_PKG`），由系统 git 拉取（先按 commit 浅拉取，不行再全量）；语言服务器只用已拉取的；依赖循环和非库依赖报错。`tools/test.sh` 用本地临时 git 仓库测这些（两版本并存、tag 挪动后锁住、update、类型报错）。
  - 测试改成自检：`tests/run` 里 80 个用例改成 `#[test]` 函数加 `assert_eq` / `assert`（格式化按字符串比较），由 `navi test` 运行（`tools/test.sh` 对没有 `// out:`、`// exit:`、`// stderr:`、`// warn:` 的文件用 `navi test`）；输出本身就是被测对象的（println、panic 和退出码、警告和错误、stdout 日志、要用 main 参数的）保留输出比对。
  - 模板字符串的类型总是 `fmt::Arguments`（spec 1.13，相当于 Rust 的 `format_args!`），不再随上下文变成 `String`；要 `String` 时显式写 `` `...`.to_string() ``（相当于 `format!`），编译器对这个写法直接生成字符串，不经过 `Arguments`。惰性：`${}` 在创建时求值，写出时才格式化。编译器、std、测试里约一千处补上 `.to_string()`（这个写法 v0.0.1 也能编译，自举不受影响）。`tools/test.sh` 的前端用例在没有 `// error:` 标注时也能报出多余的错误（以前 awk 把空的期望文件跳过，错误被当成期望）；依赖测试失败时报 FAIL，不再因为 `set -e` 直接退出。
  - `assert_eq` / `assert_ne` 的两边可以是不同类型（`A: PartialEq<B>`，同 Rust 的宏），测试里比较字符串不再需要 `.as_str()`。std 的约束按 Rust std 的习惯写（spec 1.14 第 10 条）：多个约束或约束里引用另一个类型参数时用 `where`（78 处）。Windows 上编译器去掉规范路径的 `\\?\` 前缀（std 的 `canonicalize` 同 Rust 返回 `\\?\C:\dir`，再用 `/` 拼接就找不到文件：依赖的 navi.toml 读不到，release 的 navi.exe 也找不到旁边的 lib/std）。

## 开关：命令行 `-d` 和 `NAVI_DEBUG`（2026-11-25）

原来散在各处的 `NAVI_*` 环境变量分成三类（`navi help debug` 列出全部开关）：

- 影响怎么编译的改成命令行参数：`--target`（去掉 `NAVI_TARGET`；Android 是 `--target android-arm64`，代码同 linux-arm64、链接到 bionic，去掉 `NAVI_ELF_LIBC`）、`--linker cc`（原 `NAVI_LINKER=cc`），`navi test` 也认这两个，并传给并行测试的子进程。
- 编译器的调试开关并成 `-d name[=value],...`（同 Go 的 `-gcflags=-d=...`、rustc 的 `-Z`，`compiler/src/dflags.navi`），由 main 在分发子命令前取出：`noescape`、`noinline`、`noinline2`、`nocopyprop`、`nossaopt`、`nofold`、`nofuse`、`nopoll`、`llsc`、`checkstd`、`nostrip`、`ssacheck`、`ssadump=名字`、`ssatime`、`mirdump=名字`、`escdebug`、`fmtdebug`、`linkmap=文件`。改变生成代码的开关进缓存的键（以前 `NAVI_NOFOLD`、`NAVI_NOFUSE` 漏了）。
- 运行时的调试开关并成 `NAVI_DEBUG=name[=value],...`（同 Go 的 `GODEBUG`，`rt::native::debug_var`，不分配内存）：`gctrace`、`gcstw`、`gcverify`、`gcpoison`、`gcconcstacks=0`、`gcminheap=字节`、`memprof`、`noslice`、`sliceus=n`、`stackmove`、`stackcheck`、`stackcons`、`stackprot`、`noaes`。
- 测试框架不再读 `NAVI_TEST_THREADS`、`NAVI_TEST_NOCAPTURE`（用 `--test-threads=N`、`--nocapture`）；`navi test -timeout` 以 `--timeout=时长` 传给测试程序（原来是环境变量 `NAVI_TEST_TIMEOUT`）。
- 留作环境变量的：`NAVI_STD`、`NAVI_CACHE`、`NAVI_PKG`（同 GOROOT、GOCACHE、CARGO_HOME），程序运行时的 `NAVI_MAXPROCS`、`NAVI_GC`、`NAVI_MEMLIMIT`、`NAVI_LOG`，以及工具自己设的 `NAVI_BIN_EXE_*`、`NAVI_BOOTSTRAP`。

本文档前面的记录保留当时的环境变量名。

## 下一步

1. 冷编译提速：剩下的串行部分（plan 的按序遍历、codegen 合并之后的 gen_data、链接）；GC 标记占约四分之一 CPU（保守扫描，生成的代码不做寄存器分配）；内存占用（GC 节奏）；std 的导出数据缓存；函数粒度的增量缓存。
2. 运行时：栈收缩、最后一次 STW 的并行排空。
   - 抢占（2026-11-21，用户选了回边检查而不是 Go 的信号异步抢占：GC 和栈搬移只在调用点有精确栈图）：每个循环头检查 G 的栈界限（amd64 `cmp rsp, [r14]; jb`，arm64 `ldr; cmp sp; b.lo`，同 JVM 的 safepoint poll），失败时调用共享的 `_navi_poll`：保存 SSA 分配的浮点寄存器，压入"循环的 FP + 返回地址"帧记录，以 need 0 进入 morestack，只停不搬栈（collector 按函数的栈图扫描这一帧）。`std::rt` 里的函数不检查（运行时依赖某些指令之间没有停止点）。死循环不再卡住 STW（`tests/run/preempt.navi`：GC 原来要等循环结束，约 6 秒，现在 50 毫秒）。代价：编译器自身构建测不出差别，体积多 0.8%；最紧的循环（5 条指令的求和）慢约 6～8%，排序、正则约 0～3%。
   - 按时间片抢占（同 Go 的 forcePreemptNS）：sysmon 发现一个 M 上的同一个 G 连续运行超过 10ms，就标记 `G.preempt` 并毒化它的栈界限；G 在下一个序言或循环检查进入 morestack，在那里让出（`yield_now`）。让出时记下 `G.ms_fp`（存根之上的帧记录），collector 从那里按栈图扫描，和停在那里的 G 一样。不让出的情况：在运行时代码里（由存根的返回地址查栈图）、G 不是运行状态（正在挂起）、持有运行时锁、`preempt_off`、回调 G、STW 的发起者、这次 morestack 搬过栈（它的帧还在旧栈上）。单个 M 上一个死循环不再饿死别的 G（`tests/run/preempt.navi`：原来发消息的 G 要等 20 秒，现在 15 毫秒）。
   - 让出的规则（CI 上偶发的 GC 校验失败和段错误查出来的）：只在程序自己的代码里让出（触发检查的函数不属于 std，由栈图的标志判断）：运行时可能持有 M 的状态（分配缓存）或处在两步之间，std 可能被运行时调用；持有对象锁（`G.locks`，同 Go 的 `m.locks`）时也不让出。让出回来后重新设置栈界限：让出途中被毒化的界限会让序言进入嵌套的 morestack，它的存根把界限清零后立即返回，G 恢复时界限是 0（之后的栈检查全部失效，深递归写出栈外）。顺带修了一个旧的竞争：sysmon 先设 M 的 retaken 标记再给 `NRETAKEN` 加一，G 恰好在中间从 C 返回时把计数减成"-1"，`too_many` 里 `MAX_M + NRETAKEN` 溢出 panic；现在先加计数再设标记。
   - 调试开关（复现这类偶发问题用）：`NAVI_SLICE_US=n` 把时间片改成 n 微秒（sysmon 也至少这么频繁），`NAVI_NOSLICE=1` 关掉时间片，`NAVI_GCMINHEAP=bytes` 让 GC 更频繁，编译时 `NAVI_NOPOLL=1` 不插循环检查；`NAVI_GCVERIFY=1` 失败时打印漏标的对象和指向它的已标记对象，并报告世界停止后还在分配内存的 G 和它的返回地址。教训：运行时的线程（sysmon、调度记录）和分配器里读环境变量要用 `getenv_c`（`os_getenv` 把名字复制到 GC 内存：sysmon 在 STW 期间分配，造成过漏标）。`NAVI_GCVERIFY` 加很小的 `NAVI_GCMINHEAP` 时 `gc`（内存上限）和 `goroutines`（超时）本来就过不了，与抢占无关。
3. DWARF 的变量和类型信息（三种格式现在都只有函数和行号）。
4. v0.0.2：依赖、改名 `navi`、自检测试都已完成（见上），另外做了模板字符串总是 `fmt::Arguments`、`assert_eq` 两边可以不同类型、std 约束的 `where` 写法。已发布。
5. v0.0.3（项目管理，照 Cargo；构建模式照 Go）：已发布（tag 在 727a407），自举起点改为 v0.0.3。
   - 已完成：项目目录必须有 `navi.toml`（`[package]` 的 `name` 必填），从当前目录往上找；单个 `.navi` 文件仍然可以直接编译。`navi.toml` 和 `navi.lock` 由真正的 TOML 解析器读（`compiler/src/toml.navi`，`manifest.navi`），不认识的表和键报错；项目和 workspace 在 `project.navi`，依赖图以整个 workspace 为单位加载（`deps.navi`）。编译器自己的单元测试（`#[cfg(test)]`，`navi test compiler`）和项目场景都进了 tools/test.sh。
   - workspace：根目录 `navi.toml` 的 `[workspace]`（`members` 支持 `*`、`exclude`）和 `[workspace.dependencies]`，成员写 `name = { workspace = true }`，路径相对于 workspace 根目录；整个 workspace 共用根目录的一个 `navi.lock`；成员往上找到列出自己的 `[workspace]`；根目录可以只有 `[workspace]`，也可以同时是一个 crate。在根目录运行 `navi build` / `navi test` 处理全部成员，`-p name` 选一个；在成员目录里只处理这个成员。
   - 输出放在 workspace（或项目）根目录的 `target/名字`，`-o` 仍可指定。
   - `navi new 名字` / `navi init`（`--lib` 建库）：写 `navi.toml` 和 `src/main.navi`（或 `src/lib.navi`），`git init` 并写 `.gitignore`（忽略 `target/`）；在 workspace 里创建时自动加进 `members`。
   - `navi run [-p name] [-- 参数]`：构建并运行，也能 `navi run x.navi`。
   - 测试照 Rust：已完成大部分。`navi test` 支持 `#[should_panic]` / `#[should_panic(expected = "...")]`，运行测试时设置 `NAVI`（同 Cargo 的 `CARGO`）；tests/run 全是 `#[test]`：panic 用 `should_panic`，未捕获的 panic 和致命错误（死锁、栈溢出）由测试用 `NAVI` 编译一个小程序再检查退出码和输出（同 Go 的 runtime 测试），defer 顺序和 track_caller 位置用 `catch_unwind` 断言，env_process 的子进程是测试程序自己（`current_exe` 加名字过滤）；`// skip: windows` 换成 `#![cfg(not(target_os = "windows"))]`。编译错误和警告的测试在 `tests/ui/`，前端测试同样用 rustc 的 `//~ ERROR` / `//~ WARN` / `//~^` / `//~|` 标注。tools/test.sh 不再有 `// out:` / `// exit:` / `// stderr:` / `// skip:`。`assert_msg` 加进 prelude。修了一个老问题：结果没被使用的带检查运算（`let _ = x + 1`）被 SSA 的死代码删除去掉，溢出不再 panic（现在可能 panic 的运算不删）。剩下项目的集成测试目录（`tests/*.navi`、`NAVI_BIN_EXE_名字`），和项目管理一起做。
   - 只有一种构建模式（同 Go）：已完成（`--release`、`cfg(debug_assertions)`、`debug_assert` 去掉，溢出一律检查，`navi build -s` 去掉 DWARF）。
6. 平台缺口（2026-11-20 排查：Windows 最多，Linux 几处，macOS 没有独有的）：
   - 已完成：Windows 的字符串都走 UTF-16 的 `*W` 函数（路径、环境变量、`CreateProcessW` 和 UTF-16 环境块、`GetCommandLineW` 按 C 运行时规则拆参数、控制台输出 `WriteConsoleW`），`temp_dir` 用 `GetTempPathW`，`current_exe` 不限长度，`read_link` 读重解析点（链接本身的内容）；Linux 的 `Metadata::created` 用 `statx`；`str::encode_utf16`。PE 照 Go 的链接器：COFF 符号表、DWARF 段（行号）、`.pdata`/`.xdata` unwind 表（序言 `push rbp; mov rbp, rsp`，序言位置相同的函数共用一份），不做 PDB。Windows 测试：`fs_ops`、`env_process` 在 Windows 上也跑（`sh` 或 `cmd`），新增 `unicode_os`，C 调用测试在 Windows 上用 msvcrt 的 `_snprintf` 和 ntdll 的 `RtlComputeCrc32`，gc 的内存上限用峰值工作集；Windows CI 加上单线程、GC 校验、栈搬移三种模式。`navi test --no-run` 只编译测试程序并打印路径（同 cargo）。
   - Windows 的 main 栈（64MB）只保留地址、先提交顶上 1MB，栈检查到达已提交部分的边界时在 morestack 里继续提交（每次翻倍，栈不搬），原来一开始就整块提交（计入系统的提交上限）；其他 G 的栈和 Go 一样从 64KB 起按需复制增长，本来就只提交在用的部分。
   - 剩下（较小）：定时器毫秒精度、网络读写经 64KB 缓冲、出站连接端口；Linux arm64 原子操作不用 LSE；Linux 定时器用 CLOCK_REALTIME 绝对时间；`env::vars` 看不到 C 代码加的变量（Linux）；Windows 权限只有只读位、`os::windows` 扩展少、C 回调至多 4 个参数；编译器的 SHA-256 在 Linux/Windows 是纯软件；Android 不在 CI（`tools/androidtest.sh` 可以改用 `navi test --no-run`）。
   - 2026-12-02 完成：Linux 的条件变量用 `CLOCK_MONOTONIC`（`pthread_condattr_setclock`，同计时器的时钟；原来的 `CLOCK_REALTIME` 绝对时间在系统时间往回调时，等计时器的 M 会多睡回调的那么久）；Linux 的 `env::vars` 读 libc 的 `environ`（地址经 `dlsym` 得到，glibc 2.34 之前在 libdl，链接时加上 `libdl.so.2`），C 代码 `setenv` 的变量也看得到，原来只有初始环境和 navi 自己 `set_var` 的；编译器的 SHA-256 全部用 std 的（有 SHA 指令时用指令，运行时检测），原来只有 macOS 用 CommonCrypto，Linux 和 Windows 是软件实现。Windows 的定时等待照 Go 用高精度可等待定时器（`CreateWaitableTimerExW` 的 HIGH_RESOLUTION，Windows 10 1803 起；没有时退回普通的）：条件变量（每个只有它的 M 等）改成自动复位事件加定时器，`WaitForMultipleObjects` 等两者之一，sysmon 的短睡也用定时器；原来 `SleepConditionVariableSRW` 的毫秒数到系统的 15.6 ms 节拍才结束（`tests/run/timers.navi` 的 `short_sleeps_are_short`：21 次 `sleep(1ms)` 的中位数小于 8 ms）。C 回调的参数不再限于寄存器能放下的（Win64 原来至多 4 个）：其余的从 C 的栈帧读（Win64 在 32 字节影子空间之后，SysV 依次 8 字节，arm64 依次 8 字节、Apple 按大小紧排），`tests/run/c_callback.navi` 的 `callback_with_many_parameters`（20 个参数，整数、浮点、i32、u8 混排）。`std::os::windows` 补上 Rust 有的常用扩展：`fs::MetadataExt` 的创建、访问、修改时间（FILETIME）、卷序列号、链接数、文件索引（后三个只有打开文件得到的元数据有，同 Rust），`fs::FileTypeExt`（`is_symlink_dir`、`is_symlink_file`，`FileType` 带上文件属性），`fs::OpenOptionsExt`（`access_mode`、`share_mode`、`custom_flags`、`attributes`、`security_qos_flags`），`fs::FileExt`（`seek_read`、`seek_write`，带偏移的 ReadFile/WriteFile），`process::CommandExt`（`creation_flags`、`raw_arg`）；测试 `tests/run/windows_ext.navi`（只在 Windows 上）。Windows 的权限只有只读位：同 Rust 和 Go（`Permissions` 只有 readonly），不算缺口。Windows 的 TCP 读写照 Go 把调用者的缓冲区直接交给内核（不在 G 的栈上时：堆不移动，G 等待时它的栈帧留着缓冲区；超时取消后 `op_wait` 等到取消的完成才返回，之后内核不再碰它），不再一律经 Op 里 64 KB 的中转区复制，一次调用也不限 64 KB；栈上的缓冲区照旧中转（栈会搬）。`tests/run/net.navi` 的 `large_reads_and_writes`（1 MB，堆和栈上的缓冲区轮流读，Windows 上第一次写要超过 64 KB）。
7. GC 向 Go 看齐（2026-11-21，用户要求六项都做："尽可能和 go 缩小差距"）：顺序是归还内存、栈收缩、节奏控制（mark assist、内存上限、25% 标记线程）、弱引用和 cleanup、混合写屏障（去掉最后一次 STW 的栈重扫）、精确堆扫描。六项都已完成；并发扫栈还在开关后面。之后要做：`navi test` 并行（文件之间照 go test -p，文件之内照 Rust 多线程）和测试缓存（`navi test` 现在不用构建缓存）。
8. `navi test` 提速（2026-11-22）：测试程序进构建缓存（键同 `navi build`，可执行文件名固定、放在每个进程自己的临时目录里，因为 Mach-O 签名带文件名）；多个路径时照 `go test -p`，每个路径一个子进程，`-j N` 个同时跑（默认 CPU 数），输出（stdout 和 stderr 写进同一个文件，保持顺序）按路径顺序在结束后打印，通过的一行 `ok   路径 (汇总; 秒)`，失败的打印全部输出和 `FAIL`；最后一个参数不是文件或目录时是过滤串；`-timeout`（照 go test，默认 10m，0 不限）超时杀掉测试程序。tools/test.sh 的 tests/run 改成一条 `navi test -timeout 5m tests/run/*.navi`：整个 test.sh 冷 2 分 30 秒 → 52 秒，缓存命中 36 秒。文件之内的 `#[test]` 照 Rust 的 libtest 并行：`--test-threads=N`（`NAVI_TEST_THREADS`，默认调度器的线程数）个线程，每个测试的 print 输出和 panic 消息被捕获（它启动的线程继承捕获；缓冲区在 C 内存里，加锁追加，不做 GC 分配，运行时里的 panic 也能写），只在失败时缩进打印在 `--- FAIL` 下面（同 go test 打印失败测试的日志）；`--nocapture`（`NAVI_TEST_NOCAPTURE`）照常输出；结果按测试顺序打印。`navi test ... -- 选项` 把选项传给测试程序（同 cargo test --）。会互相干扰的测试（量进程的堆和栈、改全局 GC 设置的）用一个静态 `Mutex` 串行（同 Rust 的写法）；测试程序自己调自己做子进程的，子进程设 `NAVI_TEST_NOCAPTURE`。
   - 并行测试暴露并修了三个运行时问题：① `exit_current` 先把 G 标成 DEAD 再分配空闭包，STW 不等 DEAD 的 G，`flush_caches` 和它从 M 缓存取对象并发，同一个对象被分配两次（c_callback 在负载下 80 次挂 29 次）；② morestack 存好界限后再调用函数时被 STW 毒化，嵌套的 morestack 被桩函数清零界限后直接返回，G 之后没有栈检查，`stack_headroom` 的 256K 帧写穿栈底（STACKMOVE 下 gc_pacer 24 次挂 10 次）：嵌套的现在把界限设成 POISON；③ `stack_bytes` 无锁读到搬移中的栈边界（减法溢出）；④ 死锁：cleanup G 持有自旋锁 `CL_LK` 时分配内存做 mark assist 要拿运行时锁，持有运行时锁的回收线程在等 `CL_LK`（gc_weak 约 1.5% 挂起）：照 Go（`mp.locks > 0` 不做 assist），持有对象锁时不做 assist。CI 上 gc_pacer 的堆到了存活的 5.4 倍（2026-11-23 查清并修了）：assist 只看各个队列都空就宣布标记结束，没看标记线程是否都空闲，而标记一条链表时标记线程手里正拿着唯一的灰对象，结果整条链表留给结束那次停世界（单独运行 88ms，CPU 紧张时 1–4 秒，堆随之涨）；照 Go 加上"所有标记线程空闲"；G 自己扫栈后把根交给标记线程（不留在 M 的写屏障缓冲里）。（照 Go 的 gcParkAssist 让拿不到活的 assist 等标记线程的进度抵账，会在标记线程没被调度时一直让出、卡死，已撤回；不加它，争用下的节奏也一样。）结束停顿回到约 0.1ms，8–16 个进程挤在少数核上时堆在存活的 2.03–2.15 倍。NAVI_GCTRACE 打出结束停顿的分段（stop_us、stacks_us、drain_us、drain_mb）。gc_weak 的 cleanup 测试在 stop 之后还要用到对象（否则对象在 stop 之前已死、cleanup 已排队，stop 不再能取消，同 Go）。还要查：CI 的 STACKMOVE 模式偶有进程无输出地退出（编译器或测试程序被信号杀死，`navi test` 现在会打印信号）。
   - 测试改在 spawn 的 G 上跑以后，STACKMOVE 第一次压到所有测试代码，又修了一个：`cb_exit` 记下一次回调起点（`cb_stack`）后还调用了 `unlock()`，其序言可能再搬一次栈，下一次回调就在旧栈上跑，之后 morestack 把脚下的旧栈 munmap 了（x64 c_callback 1.6%）。超时照 go test：`navi test` 把 `-timeout` 经 `NAVI_TEST_TIMEOUT` 传给测试程序，到点由程序自己打印正在跑的测试、它们已捕获的输出和 goroutine 栈再退出（父进程晚 30 秒兜底强杀）。已知编译器问题：闭包体以发散调用结尾（`|| { process::exit(2); }`）推不出类型（Rust 回落成 `()`），在 std 里因为惰性检查丢了错误，变成 MIR 阶段崩溃。另外 STACKMOVE 下 grow 顺带的收缩和 shrink 一样不在阻塞窗口和回调栈上做。并发扫栈加 STACKMOVE 下 c_callback 仍有段错误（该模式默认关闭）。
   - 归还内存（同 Go 的页堆和 scavenger）：清扫后没有对象的 span（小对象的也算）进"死 span"表，任何 size class 和大对象都能复用（原来只有大对象的死 span 能复用，小 span 永远属于原来的 class）；标记进行中只复用布局相同的（标记线程可能正在读 span 的布局）。一轮的清扫结束后，把死 span 的页还给系统（Linux `madvise(MADV_DONTNEED)`，macOS 在原地重新 `mmap`，Windows `MEM_DECOMMIT`），直到在用的页不超过堆目标（存活 + 下次 GC 前可分配）的 110%；还回去的 span 再用时页是零。sysmon 发现 2 分钟没有 GC 就唤醒一个专门的 G 做一次（同 Go 的 forcegc），不再分配的程序也能把内存还回去。`std::gc::free_os_memory()`（同 Go 的 `debug.FreeOSMemory`），`Stats` 加 `heap_bytes`、`released_bytes`。`std::gc::collect()` 改成同 Go 的 `runtime.GC()`：正在进行的一轮先做完，再完整做一轮（原来只做完正在进行的那一轮，它的根是在对象死之前标的）。测试 `tests/run/gc_release.navi`（160MB 的链表死后，堆和 RSS 降到一半以下；另一个 size class 复用这些 span，堆不再翻倍）。编译器自身构建：时间不变，峰值内存少 4%。
   - 系统页可能比 span 的对齐（8KB）大（macOS arm64 是 16KB）：只归还 span 内部完整的系统页，和别的 span 共用的首尾部分在复用时清零（第一版直接按 span 归还：macOS 的 `mmap` 拒绝不对齐的地址，"out of memory"；对齐但长度是奇数个 8KB 时会把下一个 span 的开头一起清零，GC 校验报漏标）。
   - 栈收缩（同 Go 的 shrinkstack）：一轮结束时（世界还停着）给用了不到四分之一栈的 G 打标记并毒化栈界限，它在下一个序言的检查里进入 morestack，把栈复制到一半大小（和增长共用搬栈的代码；循环检查不搬栈，留给下一轮）。每轮最多减半，最小 64KB。结束的 G 如果栈长大过就把栈还给系统（同 Go 的 gfput），空闲 G 的栈只留 64 个，其余在每轮之后由清扫 G 释放。`Stats` 加 `stack_bytes`（同 Go 的 `StackInuse`，不含主线程固定的栈）。测试 `tests/run/stack_shrink.navi`。主线程的栈（64MB，不搬）不收缩。
   - 节奏控制（同 Go 的 pacer）：堆目标 = 存活 + `GOAL`（存活 × percent，至少 32MB；有内存上限时不超过"上限 − 存活 − 栈"，至少 4MB）。一轮在目标之前就开始（触发点在跑道的 60%～95%，按上一轮标记期间的分配量调整，每次走一半，同 Go 的平滑），让标记大致在到达目标时结束；原来到达目标才开始，标记期间还能再分配一倍。标记线程是线程数的四分之一（同 Go 的 dedicated worker，原来是一半），放在单独的队列里，M 的下一个调度点优先运行（原来放在触发 GC 的 M 的本地队列，十个线程都忙时一轮下来一次都没运行，扫描全落在 assist 上）；开始一轮时请几个停在程序代码里的 G 让出。mark assist（同 Go 的 gcAssistAlloc）：标记期间 M 换新 span 或分配大对象之前，按"剩余扫描量 ÷ 剩余堆空间"扫描灰对象，先扣后台标记线程攒下的信用（同 bgScanCredit），每次只取 64 个对象；找不到灰对象且没有别的 assist 在扫时自己结束这一轮（同 gcMarkDone：单线程时标记线程要等时间片才运行）。`std::gc::set_memory_limit`、`NAVI_MEMLIMIT`（同 GOMEMLIMIT，可带 KiB/MiB/GiB/TiB）、`NAVI_GC=percent|off`（同 GOGC），`set_percent(usize::MAX)` 关掉比例；有上限时归还内存到上限的 95%。没有做 Go 的 GC CPU 上限（50%）。`NAVI_GCTRACE` 显示扫描量、assist 扫描量、目标和触发点。测试 `tests/run/gc_pacer.navi`。编译器自身构建：峰值内存少 10%～14%（2760MB → 2400MB 左右），时间多约 4%，STW 都在 1ms 以内。
   - 做 assist 时查出的问题：assist 要在分配之前做（同 Go 的 mallocgc）：放在分配之后时，assist 中途可能停下、这一轮结束、下一轮开始，返回的新对象和它的初始化写入（不带屏障）跨了两轮，漏标；`start_cycle` 原来在世界恢复之后才增加轮次号、把根对象从 MAIN 搬到 POOL、清 `MARK_DONE`：assist 马上就从 POOL 取对象，两个线程同时改一个栈，丢了灰对象（G 记录和闭包环境被回收，`c_callback` 段错误或卡住），上一轮没来得及运行的标记线程也会和新一轮的共用一个本地栈；现在都在 STW 里做完。结束的 G 清掉保存的寄存器（G 记录是被扫描的堆对象：Linux 上读 `/proc` 时阻塞保存的寄存器留着已死的链表头）。旧问题：`os_cond_wait_ns` 把局部 timespec 的地址传给 C，逃逸分析把它放到堆上，M 的调度记录等定时器时分配了 GC 内存（`NAVI_GCPOISON=1` 查到），改用 C 内存。
   - 弱引用、cleanup、驻留（同 Go 1.24 的 `weak.Pointer`、`runtime.AddCleanup` 和 1.23 的 `unique`；用户问"GC 语言为什么要弱引用"：用于缓存和去重表，Go/Java/C#/JS 都有）：`std::gc::Weak<T>`（`Weak::new(&T)`、`upgrade() -> Option<&T>`、`ptr_eq`，从同一个引用建的相等），`std::gc::add_cleanup(&T, fn(A), A) -> Cleanup`（`stop()`），`std::unique::Handle<T>`（`Handle::new(v)`、`value()`，相等的值同一个句柄，比较和哈希只看地址；表按类型描述符和哈希分桶，存弱引用，值回收后由 cleanup 删表项）。实现：弱句柄是不扫描的 8 字节堆对象，地址到句柄的表在 C 内存；cleanup 记录在 C 内存，回调闭包作为根扫描；一轮标记结束时（STW 里）对象没被标记就清空句柄、把 cleanup 排进专门的 G 依次执行；标记期间 `upgrade` 先把对象染灰（不停顿）。测试 `tests/run/gc_weak.navi`（按"绝大多数被回收"断言：std 栈帧保守扫描时，旧地址的副本会让个别对象多活一阵）。
   - 混合写屏障（同 Go 1.8 的 hybrid barrier）：编译器在堆和静态变量的写入前后都调用屏障，写入前标记被覆盖的旧值（Yuasa 删除屏障）、写入后标记新值（Dijkstra 插入屏障）；运行时的拷贝（`rt::copy`、通道收发、`reflect` 清零）同样先标记旧值。每个栈在一轮里只需扫描一次，最后一次 STW 不再重扫所有栈，只排空各 M 的屏障缓冲并重扫静态区（运行时有些地方把地址当整数写进静态变量）。补上的漏洞：闭包环境和 `defer` 记录是新分配后直接写入捕获值和参数的，没有屏障（标记期间新对象是黑的、不会被扫描）。1 万个深栈 G 的程序：最后一次 STW 从 77ms 降到 0.7～0.9ms；编译器自身构建时间多约 2%，二进制大 4.9%。
   - 并发扫栈（同 Go 的 markroot 扫栈任务，开始那次 STW 只扫静态区：上面的程序从 78ms 降到 0.07ms）已经实现，2026-11-23 起默认打开（`NAVI_GCCONCSTACKS=0` 关掉，回到开始那次 STW 扫全部栈）：没有 M 运行的 G 用 `running_on` 认领后由标记线程扫描，阻塞在 C 里的用新的 `SYS_SCANNING` 认领，正在运行的被要求在下一个检查点扫自己的栈（毒化栈界限），新建的 G 视为已扫描，所有栈扫完才能结束标记。查出并修了：G 在 `preempt_off` 里（可能正持有标记锁或在往 M 的缓冲推灰对象）自扫会自锁或交错改同一个标记栈（编译器卡住、`compress` 漏标）。之后又修了：STW 把"扫描中"的 G 当成已停下（标记线程扫完把它放回"阻塞"时 STW 已经结束等待，它从 C 返回就在世界停止时运行），现在 STW 等它回到"阻塞"再认领；assist 扫到自己时当场扫自己的栈（单线程时原来要等下一个检查点，标记结束得太晚）；`exit_blocked` 的检查把"扫描刚结束、又回到阻塞"当成错误（误报）。`c_callback` 在栈搬移模式下的偶发崩溃（线程入口闭包的环境被回收）是 `exit_current` 那个对象被分配两次的问题和回调栈起点的问题（见 8），修好后开着它在默认、单线程、GCVERIFY、STACKMOVE、STW+POISON、x64、x64+STACKMOVE 七种模式下全量通过，c_callback 在并发扫栈+STACKMOVE 下 60 次 0 次。
   - 精确堆扫描（同 Go 的堆位图，写在分配时）：每个 span 有一张表记录对象的指针字：64 字节以内的对象一个字节的掩码，512 字节以内一个字，更大的对象和数组两个字（元素类型的掩码和长度，扫描时重复）；编译器在分配点传类型的掩码（`gc_alloc_typed`，64 个字以内的类型；更大的传位图，见下），`alloc_array<T>` 由编译器内联（`gc_alloc_array`，按元素重复），闭包环境全是指针；运行时自己的分配（G 记录、通道缓冲等）仍按保守扫描。扫描用新的汇编例程 `scan_bits`（arm64 用 rbit/clz，amd64 用 bsf/btr）只看掩码里的字，全是指针的对象直接按区间扫。自举照规则：v0.0.3 编译 std 时 `alloc_array` 和 `scan_bits` 走 `std::rt::native` 里的 navi 实现。效果：不再把整数当成指针留住对象；`NAVI_GCVERIFY` 的误报消失（保守堆下，写在已扫描对象里的整数恰好像堆地址，校验把它当成漏标：基线在 x64 单线程校验模式下 120 次失败 80 次，现在 40 次 0 次）。编译器自身构建慢约 5%（最初 15%：分配多查一次 span、按段调用 `scan`；改成在分配快路径里写掩码、汇编按位扫描）。
   - 校验报告本身的问题：`put_hex`/`put_u64` 的局部数组取地址传给 `write`（可能阻塞的 C 函数），逃逸分析把它放到堆上，每打印一个数分配一次（STW 和调度记录上都不许分配）；Windows 的控制台输出同样（512 个 u16 的缓冲）。改用 C 内存。
   - 写测试时发现：std 的栈帧是保守扫描的，前面调用留在栈上的旧指针能让整条链表活下来（测试里把链表放在单独的线程上建，线程结束后它的栈不再扫描）。精确堆那一项要一起解决 std 栈帧的精确扫描。
   - 超过 64 个字的类型也精确扫描（2026-11-29）：编译器为它生成只读的位图（每字一位，按字节存，`FnGen::ptr_bitmap`），分配时把位图的地址当作掩码、字数当作长度传给 `gc_alloc_typed`/`gc_alloc_array`（长度超过 64 即表示位图），运行时 `scan_bitmap` 每 64 个字取一段掩码交给 `scan_mask`。原来这些对象整个保守扫描，查出的问题：L1 之后 `tests/run/tls_server` 在 `gcverify` 下约三成报"漏标"，是误报——`TlsStream`（204 个字）里 `Conn` 的 `eof`/`closed_write` 所在的字，高 6 个字节是在栈上构造时留下的旧指针残片，`shutdown()` 写一个字节后这个字恰好变成另一个未标记对象的地址，校验重扫时当成了指针。`tests/run/gc_precise.navi`：整数字段里的对象地址不再留住对象（原来 100 个全活），第 64 字之后的指针字段（单个对象和 `Vec` 的元素）照样保活。
