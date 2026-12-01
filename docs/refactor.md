# 编译器和标准库的重构计划（2026-11-29 审查）

这一轮 GC 误报查下来，根因是"超过 64 个字的对象保守扫描"这一类设计上的薄弱点，而不是某一行写错。用户要求把编译器和 std 里设计得不好的地方一起找出来重构。这份文档是 8 路只读审查的汇总：GC、调度器和运行时、编译器前端、中端（MIR）、后端、std 核心、std 系统和网络、std 上层库。每一项注明位置、问题、改法和规模（S/M/L）。

原则：

- 每一步单独验证、单独提交、过 CI（全量测试，gcverify、stackmove 等模式按需要）。
- 自举约束：stage1 由上一个 release（v0.0.7）编译，std 和编译器的源码要能被它编译；需要新编译器功能的改动（新 intrinsic、新属性的语义、新的分配入口）要等下一个 release 成为自举版本，旧入口保留到那时。建议在 B 阶段的编译器部分完成后出一个 release（v0.0.8）。
- 先修真实的 bug（A），再做结构性重构（B 起）。同类问题一起改，改完加检查，不让它再回来。

## 共同的病根

1. **规则靠约定，不靠检查。** "这里不许 GC 分配"、"这里不许停"、"这个字可能是指针要加屏障"、"这两处常量要一致"都只写在注释里。近几周的 GC 和调度 bug 大多属于这一类。
2. **同一件事做了好几份。** 栈帧遍历 6 份以上、类型遍历约 10 份、MIR 遍历约 12 份、路径解析和方法查找在 LSP/doc 里各一份、按类型复制粘贴的数值代码 12 份、编码器在汇编器和后端各一份。
3. **用字符串表示结构。** 缓存键、符号重定位、lang item、调试格式拿来当身份，热路径上分配和格式化。
4. **旧路径没删干净。** 后端经"内存桥"走旧的 MIR 辅助函数，两个寄存器分配器、两个分配器、过时的注释和死代码。
5. **std 里 handle 模型不一致。** 有的资源是共享的句柄，有的是按值拷贝的结构体，拷贝后状态分裂。

## A. 先修的 bug（真实的错误或安全问题，规模都小）

| 编号 | 问题 | 位置 | 改法 | 规模 |
|---|---|---|---|---|
| A1 | `AtomicPtr<T>` 把指针存成 `usize`，GC 看不见，只经它可达的对象会被回收 | `sync/atomic.navi:3323` | 字段改成 `*mut T`，标记期间存取时 shade 新旧值 | S |
| A2 | JSON 读 `\ud800A` 时 `lo - 0xDC00` 溢出 panic（12 字节的 HTTP 请求体就能触发）；数字语法过宽（`01`、`+1`、`.5`）、接受裸控制字符、没有嵌套深度上限 | `json.navi:996-1006, 1052-1099` | 检查低代理范围；严格的数字扫描；拒绝 <0x20；深度上限 128 | S |
| A3 | 库缓存用子串 `"std::build"` 判断是否用了构建变量，`use std::{build, io}` 漏判，依赖 crate 带着旧的 `--var` 值命中缓存 | `compiler/src/libcache.navi:46` | `--var` 一律进库缓存的键 | S |
| A4 | 逃逸分析的摘要只记到第 3 层（D=3），更深的逃逸丢失，调用方把局部变量留在栈上，指针悬空；SCC 迭代 30 轮封顶后用的是乐观摘要 | `mir/escape.navi:36, 725-789, 1300` | 第 D 层以下有逃逸则 `esc=D`；以下的共享类记 (D,D)；封顶时用 unknown 摘要。C2 的前提 | S |
| A5 | 跳转串接把 `PopDefer` 当作无操作，C2 把 defer 闭包的捕获留在帧里后会误编译 | `mir/thread.navi:121-173` | 遇到 `PopDefer`/`PushDefer` 清空已知事实 | S |
| A6 | HTTP/1 客户端连接池没有空闲超时，`http::get` 每次新建 Client，fd 泄漏、CLOSE_WAIT 堆积；连接复用出错后连 POST 也重发；TLS 错误转成 `io::Error` 丢了 kind，HTTPS 超时被当成普通错误重试 | `http/client.navi:81-169, 799-812, 930`；`tls.navi:190-198` | 空闲超时 90s、共享默认 Client、`close_idle_connections`；只重发幂等请求（同 Go 的 shouldRetryRequest）；`tls::Error` 保留 io kind | S–M |
| A7 | h2 服务端：对端 RST 后流从表里删掉但处理线程还在跑，可以无限开处理线程（Rapid Reset，CVE-2023-44487）；控制帧回复的队列无界 | `http/h2/server.navi:104-127`、`h2/mod.navi:361, 440, 880` | 按处理线程计数限流；控制帧队列上限，超过发 GOAWAY | M |
| A8 | 等待节点只在 signal/broadcast 时摘除：`select` 循环每阻塞一次就在其他通道上留一个节点，永不释放；定时器在提前唤醒后留到过期，带 deadline 的 IO 会堆积大量定时器 | `rt/sched.navi:976, 1033-1076, 2273` | 每个 G 复用的等待记录（Go 的 sudog），唤醒时摘掉其余记录；唤醒时删除定时器 | M |
| A9 | panic 展开没有栈边界：从 C 回调里逃出的 panic 会沿帧链走进 C 栈，把保存的浮点寄存器当 defer 链执行；`PANICKING` 不是原子的 | `rt/native.navi:558-587` | 走到 G 的 stack_hi/cb_stack 停止，逃出回调的 panic 带消息中止（同 Rust）；加测试 | S |
| A10 | `Vec`/`VecDeque`/`BinaryHeap` 的 pop、clear、truncate、remove、retain、drain 只减长度，被移除的元素仍被 GC 留着 | `vec.navi:313, 404, 462, 495, 700, 728, 865`；`collections/vec_deque.navi` | 元素含指针时清零空出的槽（标记期间先 shade） | S–M |
| A11 | `&s[a..b]` 不检查字符边界，能造出非法 UTF-8 的 `&str`（Rust 会 panic）；String 的 truncate/insert_str/split_off 同样 | `str.navi:1948, 1093`；`string.navi:277-360` | 检查边界；内部按字节的代码用不检查的版本；std-diff 写明 `&str` 是 String 缓冲区的视图 | S |
| A12 | `Once`、`OnceLock`、`LazyLock`、`Barrier` 是值类型且内嵌 WaitList，拷贝后状态分裂（Barrier 死锁、OnceLock 永远设不上），拷贝时有等待者会破坏链表；std-diff 第 34 行还写着"clone 得到同一把锁"（013710f 漏改） | `sync/prims.navi:692, 830, 1164`；`spec/std-diff.md:34` | 改成句柄（同 Mutex）；std-diff 写成一条规则：拷贝是同一个，clone 是新的 | M |
| A13 | 常量求值写同一张表有三种加锁方式（const_lock、clock、不加锁），并行 MIR 时懒检查 std 函数体与 solver 副本可能同时写 | `types/consteval.navi:125-168`、`types/query.navi:99-118, 224-230` | 先统一到一把锁（完整的改法见 E2） | S |
| A14 | 全局会话状态不复位：工作区构建时 `cache::READ` 跨单元累积（改一个成员使其他成员的缓存失效）；LSP 里 `NEXT_ID` 从不复位，长时间编辑编译器自身约 600 次分析后 u32 溢出，之后每次分析都崩溃 | `cache.navi:19`、`syntax/ast.navi:13`、`driver.navi:1240` | 每个单元/每次分析复位（完整的改法见 E1） | S |
| A15 | HTTP 服务端只在正常路径关闭连接，处理函数 panic 时 fd 泄漏、客户端挂起；accept 出错每 5ms 静默重试 | `http/server.navi:504-531, 552` | `defer` 关闭 + 每连接捕获 panic；accept 退避并记日志 | S |
| A16 | TLS 读写出错后不是粘滞的：读了一半的记录被丢掉，下一次读解析垃圾；写了一半后还能继续写 | `tls.navi:784-899, 1213` | `Conn` 里记 read_err/write_err（同 Go 的 setErrorLocked） | S |
| A17 | TLS 1.2 CBC 不是常数时间（Lucky13）：HMAC 长度依赖填充，AES 解密走查表 | `tls.navi:925-953`、`crypto/aes.navi:10-13` | 常数时间的 MAC（同 Go 的 tls10MAC）、硬件解密；或从默认套件里去掉 CBC | S–M |
| A18 | `HashMap::Entry` 是结构体（Rust 和本仓库的 BTreeMap 都是 `enum Occupied/Vacant`），`match` 写法对 HashMap 不通；`or_insert` 哈希三次 | `collections/hash_map.navi:457, 885-1020` | 照 BTreeMap 的 enum；直接写槽 | S–M |
| A19 | `slice::fill` 浅拷贝而 `copy_from_slice` 深克隆，正好反了：`grid.fill(Vec::new())` 让所有格子共享一个 Vec | `slice.navi:1009` | Rust 里 `Clone` 约束的 API 克隆，`Copy` 约束的按位拷贝；std-diff 记录 | S |

## B. GC 和运行时：把约定变成检查

这一组针对"每加一个功能就破坏一条约定"的问题，是用户最关心的部分。

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| B1 | 运行时里可能存堆地址的字段、static、数组槽都是 `usize`：没有写屏障、只能保守扫描，每处靠单独的论证或手写 `shade_range`（PollDesc.rg/wg、`static ALL`、TIMERS、CatchRec 等）。近期的 poller、CatchRec 问题都出在这里 | 引入指针形状的字类型（如 `struct Word(*mut u8)`）用于这些位置，编译器自动加屏障、生成精确掩码；gc 内部用属性显式免除。v0.0.7 下 newtype 已是指针，不依赖新编译器 | L（可逐个结构体做） |
| B2 | "g0、systemstack、sysmon、poller、STW、morestack 里不许 GC 分配、不许经过序言停下"只写在注释里，已出过至少 7 个 bug；唯一的检查只在 gcpoison 下、且快路径跳过 | 函数属性 `#[nosplit]`、`#[noheap]`（同 Go 的 nosplit、nowritebarrierrec），逃逸分析后由编译器传递检查（拒绝 Alloc、Box、堆上的闭包环境、gc_alloc 调用）；分配慢路径常开检查（g0、STW、收集中即 fatal）；写一份 `docs/runtime.md` 集中说明规则 | M |
| B3 | 编译器和运行时之间的 ABI 是重复的魔数：G 的字段偏移、M.cb、morestack 存根的保存区布局、80 字节的切换帧、defer 槽 FP-32（5 处）、栈图格式（3 处写、5 处读）、max_out=48 隐含覆盖 panic_raw 的参数 | 编译器按字段名从 `std::rt::sched::G` 的布局取偏移；帧和栈图常量集中到 `backend/frame.navi` 与 `rt::abi`；编译器输出 `_navi_abi` 数据符号，运行时启动时核对；栈图格式加版本号 | M |
| B4 | 至少 6 份栈帧遍历（扫描、搬栈、搬后检查、展开、goroutine dump、停顿检查、可抢占判断），各自解码栈图和保存寄存器 | 一个 `FrameIter` + `StackMap`（同 Go 的 unwinder），扫描和搬栈共用；去掉对旧格式栈图的兼容分支（自举编译器已输出新格式后） | M |
| B5 | gcverify 只查堆到堆的边，不查根；对保守扫描的对象会误报（今天的 TLS 就是） | Go 式的 checkmark：停世界后从所有根重新标记到影子位图，报告漏标的对象及谁引用它（帧、static 偏移、持有对象） | M |
| B6 | 写屏障：`OP_WB` 调运行时把整个值的每个字保守 shade，每次存储前后各一次；它和存储是两个独立的 SSA 值，中间不能有停止点只靠"目前没有 pass 移动它"；运行时的批量拷贝按字节范围 shade | 融合的 `StoreWB`，晚展开；按类型掩码只 shade 指针字；批量拷贝按目标 span 的掩码表（同 Go 的 bulkBarrierPreWrite）；以后加每 M 的 wbBuf 快路径。旧入口 `gc_wb` 保留到下个 release | M（wbBuf 为 L） |
| B7 | std 的所有栈帧保守扫描（标志 2），只为了少数几处把指针存成整数；static 每轮保守扫两遍 | 检查这几处，去掉 rt 以外 std 的标志 2（个别函数显式声明）；之后加栈槽活跃性；B1 之后给 data/bss 生成指针位图 | M |
| B8 | 运行时自己的分配都不带类型（G、WaitNode、通道缓冲、Timer、CatchRec、PollDesc）；分配 ABI 一码多义（`(-1,0)`、`tw=0`、`tw>64`、`mask=0`），入口在两处分别选择 | B1 之后改用 `alloc_array::<T>(1)`；`chan_new<T>` 传元素类型；以后每个类型一个 GC 描述符，统一成 `gc_alloc(size, desc)` | M |
| B9 | 两个分配器：单线程、wasm、启动阶段用的 `alloc1` 没有 mark assist、poison 检查；`MULTI` 标志两份、三处复制的设置代码 | 合成一条路径；一个 MULTI | M |
| B10 | "是不是运行时"按模块名 `rt` 判断，`std::fmt::rt` 被当成运行时（不插循环检查、帧保守、限制内联）；判断代码复制 5 处、缺省值不一致 | 一个 `code_class(f)`，按 `std::rt` 的完整路径 | S |
| B11 | 声明为阻塞的 C 调用：`enter_c` 之后 extern 存根的序言仍可能进 morestack、为 STW 停下或搬栈；morestack 为此有 `was_blocked` 分支（出过 2 个 bug） | 在 `Machine::call_c` 里、存根序言之后内联 enter/exit；存根里立刻取 errno；然后删掉 was_blocked 路径（保留到下个 release） | M |
| B12 | G 的状态分在约 12 个字段，栈界限字被 5 种请求共用、正确值在 5 处手算；morestack 211 行 | 先 `restore_guard(g)` 一处计算（S）、morestack 拆阶段（S–M）；再合成一个原子状态字 + `cas_status` 调试检查（L） | S→L |
| B13 | 四种锁、隐含的加锁顺序；`obj_lock` 争用时 `sched_yield` 自旋（用户的 Mutex 争用时烧 CPU、无公平性）；解锁计数在 0 截断掩盖不配对 | 锁等级表 + `NAVI_DEBUG=lockrank`；obj_lock 自旋后在 futex/信号量上睡眠；运行时自旋锁统一一个带计数的原语 | M |
| B14 | 通道每次接收一次 GC 分配，select 分配多个 Vec；无缓冲发送有三套会合规则，依赖各路径正确调用 kick | 同 Go 的直接交接：等待中的接收者记录目标地址，发送方直接拷贝过去；一套协议覆盖 send、select、deadline。依赖 A8 | L |
| B15 | 运行时小件：5 种带超时的 park、3 份系统 M 启动代码、forcegc/cleanup/js 事件各自的 lk/G/PARKED/WAKE；OS 代码按函数 cfg 混在 sched.navi | 一个 `park(locks, deadline)`；`new_system_m(kind)`、`ParkedHelper`；拆出 `rt/os_unix|os_windows|os_js` | S–M |
| B16 | 运行时死代码：未用的 intrinsic（fs_open 等、os_system、set_stack_limit）、v0.0.7 已内联的后备（scan_heap、unmarked_at、alloc_array）、无调用者的 `rt::alloc`；过时的文件头注释；运行时读 std `Sender` 的第一个字找通道 | 删除；`SelectCase` 直接带 `Chan` 指针 | S |

## C. 编译器后端

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| C1 | 死代码和过时文档：`preg`/`promoted`/`opreg`/`load_val` 等提升路径（preg 永远是 -1）、无调用者的 `place()`、未用的 `FnGen.blocks`、`Gen.lock`、DK_*；lower.navi 文件头还写着"每个 MIR 局部变量都在帧里"；machine.navi 两处注释互相矛盾 | 删除，重写文件头说明 SSA 的 ABI | S |
| C2 | 每个 op 的性质散在多处手写的谓词里（is_call、remat、pure、safe_anywhere、has_effect、may_panic、keeps_flags），漏写 is_call 会让调用者保存寄存器被悄悄破坏；`loop_depths` 两份；支配树每个函数最多算 5 次 | `OpInfo` 表（同 Go 的 opcodeTable）；`ssa::Func` 上缓存支配树和循环信息 | M |
| C3 | 旧的 MIR→机器码路径名义上没了，实际上 intrinsic、闭包、defer、所有 C 调用仍经"内存桥"（SSA 值存到帧里，再造假的 MIR 局部交给旧辅助函数）；部分 intrinsic 实现两遍；旧辅助函数占用 8 个寄存器，amd64 只剩 5 个可分配；桥区域保守扫描，残留指针会留住对象 | 按 op 族改成原生 SSA op（闭包、defer、原子操作、`OP_CCALL`、系统 intrinsic），每族一次提交；然后删掉约 1000 行旧辅助函数 | L（分步） |
| C4 | ssagen 和发射器之间靠位置约定：SSA 值带回 MIR 的 Term/Stmt/Rvalue，发射器重新遍历 MIR 操作数、按个数消费参数；字的分类在 ssagen 和 lower 各算一遍；lower.navi 里散着目标相关的判断（`code_unit==4` 当作 arm64，9 处；按架构字符串选对齐等） | 一个 ABI 模块生成自描述的调用描述符；`Machine` 返回 `TargetInfo`。依赖 C3 | M |
| C5 | 两个寄存器分配器并存（线性扫描作为后备和 `-d oldregalloc`）；`greedy::allocate` 一个函数 728 行 | greedy 处理所有函数，删除 regalloc.navi，拆分 allocate（docs/ssa.md 的 R4） | M |
| C6 | lower.navi 6669 行：`gen_ssa` 590 行、`ssa_value` 604 行；`Gen` 还负责数据、描述符、汇编文件、入口、运行时例程、并行；工作线程和主线程两种模式，放置函数的代码写了两遍；运行时例程放在 `Machine` trait 里（每架构约 500 行） | 拆成 pipeline、frame、blocklayout、emit_*、objdata、rtgen、parallel；主线程也走 FuncOut + merge；`RtRoutines` 与 `Machine` 分开 | M |
| C7 | 符号和重定位用有含义的字符串（`%S<k>`、`.r`/`.c` 后缀、`name#sig`、按前缀识别 `_navi_str<N>`）：只有 `grp.sym` 预先编号，每个直接调用的 `X.r` 重定位在串行合并时按字符串哈希解析；调用点查表用格式化的字符串键 | 先预编号 `${sym}.r`（S）；再改成 `SymRef` 枚举和整数键（M） | S→M |
| C8 | 编码器在 asm/ 和 backend/ 各一份；三个链接器各是一个 500–680 行的函数 | 共享的每架构编码模块（汇编器作为后端的测试基准）；链接器共用布局和重定位 | M |

## D. 编译器中端（MIR）

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| D1 | 没有共享的 IR 遍历，约 12 份手写遍历，对"取了地址"的判断互相不一致（`&*s.r` 让 copyprop 钉住 `s`，无逃逸分析时 `s` 装箱）；CFG 辅助函数重复（两份 Tarjan），`cyclic_without` 是平方级 | `mir/visit.navi` + 共享的 `LocalFacts`；`mir/cfg.navi` | M |
| D2 | 没有 MIR 校验器：P_INDEX 局部从不装箱、内联时块是写时复制而 boxing 原地修改、`Const` 跨函数共享、不可达的 `Term::None`、闭包环境偏移一个字段，这些不变式都没检查 | `mir::check`，测试时 `-d mircheck` 每个 pass 后运行 | M |
| D3 | 内建 impl 的 shim 在优化器之后才生成，逃逸分析对它们手写模型（含"Debug 的 shim 留住 Formatter"特例），从不内联；原始类型的运算在三处分别降级 | 在可达性分析时生成 shim，得到真正的摘要并可内联；原始类型的内建 trait 当 intrinsic | M–L |
| D4 | 懒构建的函数跳过整个管线：两份运行时根列表不一致，漏了 `gc_alloc_typed`/`gc_alloc_array`（所有生成代码的分配入口），它们不内联、不做 copyprop/SROA、取地址的局部一律装箱，`#[inline(always)]` 无效 | 一张根表（S）；懒路径跑同一条管线（M） | S→M |
| D5 | 逃逸分析在清理之前运行：去虚化内联闭包体后，留下的死闭包聚合仍让所有捕获逃逸（`filter(|x| **x > k).count()` 里 `k` 上堆） | 逃逸分析前先跑一轮 copyprop、refprop、死赋值删除 | S–M |
| D6 | IR 的别扭编码：常量操作数带一个假的 `local_place(0)`，断言的 len/index 是对局部 0 的假读；`Bin.pos==0` 在 copyprop 里表示"不会溢出"，ssagen 却总加溢出检查（生成的循环自增也被检查；溢出的 shim 加法可能被当死代码删掉） | `Bin`/`Un` 显式的 `checked` 标志（S）；`Operand` 改成枚举（L，约 100 处） | S→L |
| D7 | 内联大小在被调用者自己内联之前测量，一轮内可能几何增长 | 每层安装后重算，或按 Go 的方式记预算 | S–M |
| D8 | 模板字符串、print、select 的降级重复（Spec 聚合构造 3 遍）；`direct_templates` 就是 escape 开关，`-d noescape` 改变的是降级结果；显式的 `Stmt::Box`；C1 之后 `Builder.boxed` 已无用 | 共享辅助函数；拆开两个开关；去掉显式 Box 和死分支 | S–M |
| D9 | 多个 MIR 构造器（Builder、Sb、Harness、int128::Lower、手拼的 fmt_closure、ctor_thunk）各自做收尾步骤，有的漏 int128 降级；intrinsic 的性质散在多张字符串表；两份 shape 键的逻辑必须一致 | 一个 `FuncBuilder` + `finish_func`；一张 intrinsic 表；稳定的 shape 键算一次再编号 | S–M |

## E. 编译器前端和驱动

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| E1 | 全局会话状态（目标、链接器、变量、包、READ、OVERLAY、NEXT_ID 等）散在 static 里不复位（A14 是其后果）；诊断不一致：错误只记起始位置、附注拼进消息、std 的警告按路径前缀过滤、`#[test]` 签名错误由驱动 eprintln（build 和 LSP 看不到）、懒检查的 std 函数体错误变成字符串丢失 | `Session` 结构体；`Error { file, lo, hi, severity, msg, notes }`，测试属性检查移到 types/check | M |
| E2 | 多线程共享 `types::Info` 的方式脆弱：全局 `Ctx.par` 在约 14 处开关、可重入的 qlock 手工记录持有者、worker 的 Collector 副本共享未同步的 HashMap、`generics_of`/`fn_sig_of` 未命中时直接插入共享表（A13 是其中一个后果）；trait 求解器只挂在 FnCtx 上，每次缓存未命中都造一个临时的函数体上下文 | 收集和检查之后冻结签名表（预先算好 generics、签名、impl、常量），只读的 `Sigs`；懒检查的 std 函数体用每个定义一个 once-cell；去掉 `ctx.par`；抽出 `Solver`，每个定义缓存 ParamEnv | L |
| E3 | 类型的结构遍历手写约 10 份，覆盖的种类各不相同（可能的错误：`fn f() -> [impl Display; 2]` 推不出隐藏类型）；热路径用格式化字符串当缓存键（method_cache、两份 selection 缓存、trait_key、impl_key、lang item 按字符串查）；stage0 的 S 表达式 dump 出现在用户看到的错误里，还被穷尽性检查当作身份 | 一个 `fold_type` + `any_type`；TraitRef 驻留成 u32，整数键，lang item 用常量；错误消息用 syntax/print，身份用 id | M |
| E4 | 路径解析、方法查找在 LSP、doc、find_lang 里各写一份，与真正的规则不同；glob import 每轮全量重算，有歧义时报"未解析"；驱动里两份依赖顺序 DFS；dflags 名字拼错时静默为关 | `resolve::Info::lookup_path` 与统一的方法探查（带枚举模式给补全用）；glob 改工作表；顺序算一次；dflags 校验名字 | M |

## F. std 核心

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| F1 | `num.navi`（8060 行）和 `num/ext.navi`（16689 行）是"用已删除的 Go 工具生成一次、之后手工维护"的按类型拷贝，每个修正要改 12 遍；`sync/atomic.navi` 8 份拷贝（`AtomicU64::fetch_add` 用 CAS 循环而 `word_add` 现成）；iter 的按类型 impl 同样 | 把 `tools/numdocs.py` 扩成代码+文档的生成器，`tools/test.sh` 加 `--check`；或者写成私有泛型辅助函数（值类型按类型特化，没有字典开销） | M |
| F2 | 位运算是按位循环（count_ones、leading/trailing_zeros、swap_bytes、reverse_bits、to/from_le_bytes），在浮点格式化、int128、deflate、x509 的热路径上 | 现在用 SWAR 和二分（纯 navi）；下个 release 后改成 intrinsic | S |
| F3 | 批量内存操作逐元素做：Vec 的 insert/remove/split_off/append/drain、String 的 insert/remove 每次复制尾部、`str_eq`/`eq_slices` 逐字节比较、子串查找朴素 O(nm)、`hash_slice` 每字节一次 write_u64；排序每次归并都分配，`sort_unstable` 也分配；Vec 容量按 2 的幂取整（`with_capacity(n)` 最多浪费一倍），`collect` 不看 size_hint；HashSet 集合运算立即分配（BTreeSet 是惰性的） | 走 `rt::copy`、extern `memcmp`/`memchr`（wasm 后备）、`[u8]` 特化；一块暂存区的归并、原地 pdqsort；容量同 Rust；惰性适配器 | M |
| F4 | 没有 `Borrow`：`HashMap<String, _>` 查找要 `get(&x.to_string())`，仓库里 46 处，每次分配 | `std::borrow::Borrow` 和 `get<Q>`（先确认 v0.0.7 能编译） | M |
| F5 | 编译器用的 lang item 是公开 API（`slice::eq_slices`、`str::str_eq`、`fmt::Spec` 的公开字段、`mpmc::SelectCase` 等），编译器经多张字符串表找它们 | 集中到隐藏的 `std::rt::lang` 和编译器里的一张路径表；旧路径保留转发到下个 release | M |
| F6 | `char::is_alphabetic` 对所有非 ASCII 返回 true，`is_numeric` 只认 ASCII，大小写映射手写，而完整的 Unicode 表在 regex 里 | 表移到共享的 `std::unicode`，char 和 regex 共用 | M |
| F7 | spec/std-diff.md 过时或缺项：原子类型那行、Mutex clone 那行、RangeInclusive 那行；未记录的差别（Entry、没有 BuildHasher、HashSet 立即求值、ParseIntError 没有 kind、`&str` 不检查边界、`assert_msg`、Once 等的拷贝语义）；`marker: Option<T>` 应为 PhantomData | 补全；随 A、F 各项一起改 | S |

## G. std 系统和网络

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| G1 | 资源的 handle 模型不一致：`TcpStream` 等是共享的堆句柄（正确），`File { fd }` 是值（关闭只影响这一份，fd 复用后写到别的文件）、`Child` 每份各自缓存状态（两份都 waitpid）、`TlsStream`/`Conn` 序号和位置按份分裂、`Body` 的 pos 按份 | OS 资源一律是带状态字的 `&mut` 堆句柄（同 Socket） | M |
| G2 | 错误逐层拍平成字符串：`io::Error` 没有 source；HTTP 服务端按 `e.to_string().contains("too large")` 选状态码；`json::Error` 只是字符串，按前缀判断是否 IO 错误 | `std::error::Error` 带 `source()`，`io::Error` 可带内部错误；类型化的错误种类 | M–L |
| G3 | 两套 OS IO 层：`std::sys`（裸 fd、阻塞）和 `net::sys`（Socket + netpoll），errno/EINTR/cstring 重复；管道、stdin、waitpid 占用 OS 线程，没有 deadline；stdin 是没有锁的 static 缓冲区 | 一个 `sys::fd`（同 Go 的 internal/poll.FD）给 socket、管道、stdio、文件共用；stdin 加锁 | L |
| G4 | 没有传输层 trait：`NetStream` 固定是 TCP 或 TLS，`TlsStream` 转发不了关闭和 deadline；同一个 `Client::timeout` 在 h1 是每步超时、在 h2 是整个请求 | `net::Conn` trait + 绝对 deadline；客户端真正的总超时和 Dialer | M |
| G5 | `tls.navi` 5200 行：握手消息没有类型（ServerHello 解析 5 遍）、魔数、`hs_buf` 平方级、transcript 每步重哈希、两套套件类型；测试钩子在公开 API 和记录路径里；x509 混着解析、验证、密钥、三个平台的根证书 FFI；HTTP 客户端每个连接重建 TlsConnector（复制整个系统根证书池，会话缓存用不上） | 拆成 `tls/` 目录，类型化消息、key schedule；可注入的 RNG；x509 拆分；每个 Client 一个连接器 | L |
| G6 | 字节辅助函数重复（be32/push16 等在 tls、h2、aes、gcm；deflate 表两份；quote、vec_of 两份） | crate 内部的 `bytes` 模块 | S |

## H. std 上层库

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| H1 | serde 的 `Content` 每层都深克隆子树，内部标签和 untagged 的枚举随嵌套深度平方增长 | 按引用的反序列化器（同 serde 的 ContentRefDeserializer） | S–M |
| H2 | JSON 每个 token 都分配：`to_writer` 先拼整个字符串、`from_reader` 先读全部、每个键和字符串新建 Vec、每个数字经临时 String；没有 `Serializer<W>`；`json::Value` 不能 `to_value`/`from_value`、不是 Deserializer、没有 From/Index | 借用切片、直接 write_fmt、`Serializer<W: Write>`；Value 的 Deserializer、ValueSerializer、From、Index | M |
| H3 | 很多 std 类型不能序列化（chrono、Url、Duration、PathBuf、IpAddr、i128、Result、超过 4 元的元组），derive 没有 `with`/`serialize_with`/`transparent` 等出口 | 补 impl；先加 with 系列和 transparent | M |
| H4 | cli 的 builder 照 clap 的按值写法，每次调用都 clone 整个 Arg/Command（没有 move 时是深拷贝，O(N²)），和其他 builder（`&mut self -> &mut Self`）不一致；`get_one` 解析失败返回 None，派生按类型名的文本选解析器，FromStr 的错误丢失 | 改成 `&mut self` 风格；`ValueParser::of::<T: FromStr>()`，派生对每个字段生成；与编译器的 cli 一起按自举顺序迁移 | M |
| H5 | csv 每个字段一个堆对象，`read_record` 不复用调用方的缓冲区，反序列化每行克隆一次表头 | 一个缓冲区 + 字段边界（同 csv crate） | M |
| H6 | Url 每个部分一个 String 再加整串，setter 每次重建；服务端每个请求先格式化再解析 Url | 一个字符串 + 偏移（同 url crate） | M |
| H7 | log 运行时从文件路径推模块名（worktree、改名目录下出错，每行分配）；ThreadRng 是全进程一个生成器加一把锁；日期换算重复 5 份、星期表 2 份、program_name 2 份、大小写转换 2 份；cli/csv/chrono 单文件过大 | 编译器把 module_path 放进 Location；每个工作线程一份状态或批量块；共享的日期辅助模块；拆文件 | S–M |

## 建议的顺序

1. **A 全部**（bug，约 19 项，多数 S）。其中 A4、A5 是继续闭包 C2 的前提。
2. **B 的检查类**：B2（属性和常开检查）、B3（ABI 常量单一来源）、B5（checkmark）、B10、B16、C1（死代码）。这些让后面的改动出错时立即暴露。
3. **B 的结构类**：B1 → B8 → B7（指针类型化、带类型分配、精确帧），B4、B6、B11、B12、B13；然后出 release v0.0.8，让 std 可以依赖新的编译器功能。
4. **C、D 的基础设施**：C2、D1、D2、D4，然后 C3（去掉内存桥）→ C4 → C5 → C6、C7。
5. 闭包上栈 C2、C3（docs/closures.md）在第 1 步之后即可继续，也可以排在第 4 步之后。
6. **E、F、G、H** 按需要排，其中 F1（生成器）、F3、G1、G2、H1、H2 收益最大。

审查的原始报告（按区域）在 `~/.navi-wip/audit/`。

## I. 单态化和 Fn trait 之后（2026-11-30，见 docs/mono.md）

| 编号 | 问题 | 改法 | 规模 |
|---|---|---|---|
| I1 | 带捕获的闭包仍能转成 `fn(A) -> B`，编译器和 std 里有 105 处靠它（`util::par_for`、http 的处理函数、`thread::spawn`、`catch_unwind`、调度器的 `go` 等）；`fn` 因此还不是单纯的函数指针 | 每个闭包都有自己的类型（同 Rust），只有不带捕获的能转成 `fn`；if/match 的分支各是一个闭包时，不带捕获的统一转成 `fn`，带捕获的报错；接收闭包的参数和字段改成泛型或 `&dyn Fn`；运行时接口改成 `&mut dyn FnMut()` | L |
| I2 | js-wasm32 上 `thread::spawn`、`catch_unwind` 改成 `F: FnMut` 后，`collections_release` 的 `removed_values_are_freed` 稳定失败（396 个删掉的值里 126 个活着）；原生平台通过，测试里加一行打印就通过。CI 在 macos-x64 上也偶发过一次。疑似某处陈旧的地址被当成根 | 找出留住它们的根；和 I1 一起做 | M |
| I3 | `str` 的 `Pattern` 只对 `fn(char) -> bool` 实现，闭包不按类型生成代码：对 `F: FnMut(char) -> bool` 的通用 impl 会和 `char`、`&str` 的 impl 重叠，一致性检查没有否定推理 | 一致性检查知道闭包和函数项类型只实现 `Fn`/`FnMut`；然后改成通用 impl | S–M |
| I4 | CI 偶发：`NAVI_DEBUG=gcverify` 下 “concurrent mark missed reachable objects”（2026-11-30 macos-arm64 的 gc_weak、linux-arm64 的 wait_cleanup），Windows 的 std 文档测试里 fs 操作报 “The handle is invalid”（同日两次）；本机复现不出 | 找出漏标的对象和句柄失效的原因 | M |

D9 的“两份 shape 键”已随单态化删除（902a590）。

## 进度

| 组 | 状态 |
|---|---|
| A | 完成（2026-11-29）：A1–A19 各一个提交，测试见各提交说明。A3 查清后不是缓存取到旧值，而是 std 自己含 `"std::build"` 字样，每个新的 `--var` 值都让 std 和所有 crate 重编；A14 第一次改法（每个单元清空读过的文件）让依赖的改动漏出程序的缓存键，CI 的 dependencies 测试发现，改成每个单元从单元之前读过的文件开始。留到后面的：A8 只做了清理（摊还 O(1)），Go 式的等待记录和直接交接是 B14；A17 只做了 MAC 和填充的常数时间，AES 解密仍是软件查表（用 CPU 指令解密留待以后，归入 G5） |
| B 的检查类、C1 | 完成（2026-11-29/30）：B16 运行时的死代码和过时注释；C1 后端旧路径的死代码（顺带发现代码生成的工作线程无锁写共享的布局缓存，改成按原意加锁）；B10 "运行时"按 `std::rt` 的路径判断（`std::fmt::rt` 不再被当成运行时）；B2 运行时检查（分配器慢路径：g0 上或停住世界的 G 分配即 fatal，查出 `start_cycle` 在停住世界时为闭包捕获的变量分配单元、运行时的输出经阻塞调用分配）和编译时检查（`#[noheap]`，逃逸分析之后沿调用链检查，见 docs/runtime.md）；B5 `gcverify=2` 从根重扫（std 和运行时的帧精确之前有误报，只用于调试）；B3 的一部分：G、M 的字段偏移按字段名取自布局。B3 余下的（栈图格式、存根保存区、defer 槽等常量的单一来源）并入 B4 做 |
| B 的结构类（部分）、发布 | B1、B8、B7 完成（2026-11-30）：类型超过 64 字的对象用指针位图分配（不再整块扫描）；运行时的记录（G、WaitNode、Timer、PollDesc 及其数组）和 channel 的缓冲区按类型分配；std 的帧按栈图精确扫描，只有运行时（`std::rt`）的帧整帧保守扫描。随后发布 v0.0.8。B4、B6、B11–B15 暂缓 |
| B13、调度（部分） | 2026-11-30：运行时的自旋锁（对象锁、收集器的链表锁和标记锁）抢不到时先读锁字空转一会儿再让出 CPU（原来每轮都 `sched_yield`）。审计说“用户的 Mutex 争用时烧 CPU”不准确：它争用时会停放等待者，空转的只是运行时内部的短锁。顺带查出调度器的问题：没活的 M 立刻偷别的 M 的 runnext、偷不到立刻在条件变量上睡，于是通道的每条消息都在两个线程之间交接、每次叫醒一个线程；改成先空转 20 µs 看各队列、最后才偷 runnext（同 Go 的 spinning M），两个线程间的通道消息：有缓冲 581 → 53 ns，无缓冲 8.9 µs → 450 ns；编译器构建、空闲 CPU 不变。没做：锁等级表 |
| B4、B6、B11、B12、B14、B15 | 评估后暂不做（2026-11-30）：B6 写屏障在编译器构建的采样里不到 0.5%；B14 每次接收的一次小分配约 20–30 ns，改直接交接要处理停放时栈被移动（Go 的 activeStackChans）；B12 的 restore_guard 要合并 STW、抢占、收缩、压力测试几种请求，之前就因可能和 nopreempt 形成活锁暂缓；B4、B11、B15 是没有已知错误的结构重构。都留在表里，有实际问题时再做 |
| G1 | 完成（2026-11-30）：`File` 和子进程的管道是同一个描述符的句柄（`sys::Fd`），关闭一份即全部关闭；`Child` 的各份共享退出状态（一份 wait 后其余不再 waitpid 或 kill 可能已被复用的 pid）；`TlsStream` 的各份共享连接状态（序号、缓冲的明文）。`Body` 不改：内存中的字节是值（各份各自读，重定向重发靠它），读取器本来就是共享的 |
| E2（部分） | 2026-11-30：先在编译器和全部测试上跟踪了线程共享 `types::Info` 时谁在写签名表：只有常量求值（有自己的锁）在写，签名表在并行阶段之前已经齐全，竞争是潜在的。于是把"并行时签名表只读"变成检查（`Collector::sealed`，写了就是内部错误）。之后 `ctx.par` 改成并行阶段的计数（`enter_threads`/`leave_threads`，原来七处手工开关，有两处没开就关）。评估 Solver 抽取时采样了编译器自己的构建：类型查询不在热点里（不抽），最热的是分配器——死 span 全在一条链上，每要一个新 span 都在锁里走整条链（标记期间只能复用同布局的），线程排队；改成按大小和布局分链后，编译编译器 11 s → 5 s |
| G2 | 完成（2026-11-30）：`std::error::Error`（`source()`），`&dyn Error` 相当于 Rust 的 `Box<dyn Error>`；std 的错误类型都实现它；`io::Error` 持有任意错误；csv、tls、http 的错误保留下层错误作 source；`json::Error` 分类（`Category`）、带行列、保留 IO 错误；HTTP 服务端按类型化的 `HeadError` 选状态码。顺带查出并修了三个编译器问题：函数体的值强制转换到 `&dyn` 返回类型时生成 MIR 崩溃（函数体块的类型没记录）、trait impl 不检查超 trait（`impl A for S` 而 `S` 没有 `A` 要求的 `Display` 也被接受，到生成代码才失败）、`navi help debug` 溢出 |
| F3 | 完成（2026-11-30）：字符串和字节切片的比较走 `memcmp`（js-wasm32 每次比 8 字节），子串和字符查找先用 `memchr` 找首字节、误判多了换 Rabin-Karp（同 Go 的 strings.Index），Vec 的 insert/remove/split_off/append/drain 一次 `rt::copy`，稳定排序只用一块暂存区，`sort_unstable` 原地 introsort，容量增长同 Rust（`with_capacity(n)` 就是 n），`collect`/`extend` 按 size_hint 预留，HashSet 的集合运算惰性，字节切片一次哈希。M 系列 Mac 上：1 MB 字符串比较 2.5 ms → 17 µs，1 MB 查找 19 → 2 ms，`Vec<String>` 头部插入快 12 倍，排序快 1.3–2.5 倍，100 KB 的 `Vec<u8>` 键哈希快 12 倍。顺带修了长数组重复式（`[x; N]`）按元素展开的问题（`[7u8; 100000]` 让 arm64 的条件跳转超出范围）。String 的 insert/remove 仍复制尾部（经 Vec，已是一次复制） |
| G3 | 完成（2026-11-30）：标准输入的读加锁（之前多个绿色线程同时读会丢行、断行：测试里 3000 行只有约 1300 行完整）；子进程的管道在 Unix 上非阻塞并登记到 poller（同 Go 的 internal/poll.FD），读写等待时停放绿色线程而不占 OS 线程，关闭管道会叫醒正在读它的线程；交给另一个子进程时恢复阻塞（同 Go 的 File.Fd）；`wait_with_output` 用两个绿色线程读，去掉了占 OS 线程的 `poll()` 循环。之后 Unix 的 socket 也改用同一个 `sys::Polled`（非阻塞、登记、按截止时间等待），网络层的 errno、EINTR/EAGAIN、O_NONBLOCK、C 字符串改用 `sys` 的（不再各写一份）。Windows 的 socket 走 IOCP，管道不能登记，仍各自一套。管道的超时不做：Rust 的 `ChildStdout` 等没有这个 API |
| E1、E3（部分） | 2026-11-30：`#[test]`/`#[bench]` 的签名和 `#[should_panic]` 移到类型检查（每个错都带位置报出，LSP 也看得到）；生成代码后再看一遍类型检查阶段之后加进来的错误（防御性的：std 单独编译时整体检查，缓存里的不会有错）；类型的结构遍历合成 `fold_type`（`-> [impl Display; 2]` 原来推不出隐藏类型），泛型参数里允许 `impl Trait`（同 Rust）；错误消息和穷尽性检查用 `syntax/print` 代替 S 表达式 dump，或模式、不透明范围不再用魔法字符串当身份；两个 glob 导入同名时报“有歧义”而不是“找不到”。没做：`Session` 结构体、`Error` 带结束位置和附注（LSP 只标起点）；格式化字符串缓存键和抽出 Solver——采样编译器自己的构建，类型查询不在热点里 |
| H1 | 完成（2026-11-30）：serde 的 `Content` 不再逐层深拷贝（navi 的复制本来就共享序列和映射；只在把字符串交给 visitor 时复制）。嵌套 60 层的内部标签枚举快 23 倍，untagged 快 14 倍 |
| H2（部分） | 2026-11-30：浮点解析先试精确乘除（Go 的 atof64exact；Eisel-Lemire 放弃的 0.25、12345.75 之类曾走大整数路径，每个数字分配 440 字节）；JSON 读不含转义的字符串时直接切输入（键和跳过的值不分配，不再重查 UTF-8），写字符串整段复制、整数不经字符串。8 MB 记录：读 247 → 112 ms，写 91 → 64 ms。未做：`Serializer<W: Write>`（`to_writer` 仍先拼成整个字符串）、`json::Value` 的 Deserializer/From/Index |
| H2 | 完成（2026-12-01）：`json::Serializer<W: Write, F: Formatter = CompactFormatter>`（同 serde_json：`new`、`pretty`、`with_formatter`、`into_inner`；`Formatter` 只有放空白和标点的方法，`CompactFormatter`、`PrettyFormatter::with_indent`），文本进它自己的缓冲区，攒到 32 KB 或一个值写完时交给 writer；`to_writer`、`to_string`、`to_vec` 共用它（后两者不交给 writer，直接取缓冲区），原来的 `Writer` 去掉；浮点直接格式化进缓冲区（原来经模板）。`Value` 和 `&Value` 实现 `Deserializer`（原来先整个转成 `Content`，每层复制一遍），`to_value` 经 `ValueSerializer`（原来经 JSON 文本），补了 `From`、`IndexMut`、按键或下标的 `get`/`get_mut`、`as_*_mut` 等。8.8 MB 记录 `to_writer` 到文件：55 → 42 ms，每次 1.56 → 1.05 G 条指令，峰值 RSS 88 → 75 MB（值本身 47 MB）。另发现编译器的问题：`&str` 当 `&dyn Expected`（impl 给 `str`）运行时 SIGBUS，`serde::private` 的错误路径（内部标记的枚举读到非对象等）因此崩溃；json 里绕开了（`Want` 包一层），编译器和 private 未改。读的一侧（同日）：serde_json 的 `Deserializer<R: Read>`（`new`、`from_str`、`from_slice`、`from_reader`、`end`、`into_iter`）和 `StreamDeserializer`，输入是 `StrRead`、`SliceRead` 或 `IoRead`；原来的 `json::Reader` 去掉，`json.navi` 拆成 `json/mod.navi` 和 `json/read.navi`。`from_reader` 不再先读完：`IoRead` 每次向 reader 要 32 KB（两块缓冲区轮用），解析到块尾再读下一块，跨块的字符串、数字复制到暂存区，丢下一块前数它的换行（每次 8 字节），错误的行列不变；从 reader 读的字符串含非 ASCII 字节时才检查 UTF-8。含转义的字符串解码进可复用的暂存区（原来每个新建 Vec，visitor 再复制一次）。映射键的类型错误现在指向键本身（原来指向它前面的逗号后）。`Number::as_f64` 同 serde_json 返回 `Option<f64>`。8.8 MB 记录（整个进程，9 次中位数）：`from_reader` 成 `Vec<Rec>` 112 → 100 ms、2.49 → 2.24 G 条指令、峰值 RSS 62 → 44 MB；成 `Value` 161 → 147 ms、131 → 109 MB；`from_str` 2.50 → 2.18 G 条指令；边生成边读的 200 MB 输入峰值 RSS 1.9 MB |
| F6、F4、F2、H3、H7 | 完成（2026-11-30）：F6 字符分类和大小写映射改用 Unicode 表（原来 `is_alphabetic` 对所有非 ASCII 为真、约一千个字符大小写映射错，和 Python 的 unicodedata 逐码点比对无差异），表从 regex 移到 std 共用；F4 `std::borrow::{Borrow, BorrowMut}`，集合的查找按 Rust 的签名（`HashMap<String, _>` 可用 `&str` 查）；F2 位运算改用 SWAR 和二分（原来逐位循环），`to/from_le_bytes` 按内存解释；H3 元组到 16 元、`Result`、i128/u128（serde trait 新增方法）、IP/套接字地址、`Url`、路径、chrono 日期时间、`Duration`、`SystemTime`、`BinaryHeap` 可序列化，顺带修了编译器：impl 的 where 子句约束投影（`T::Err: Display`）时整个 impl 不生效；H7 log 的 target 由编译器给出的模块路径（`Location` 新字段）而不是运行时按文件路径猜，`ThreadRng` 每个 OS 线程一个生成器（8 线程并发 75 → 8 ns/个） |
| 后续 | arm64 后端没有分支松弛：超过 1 MB 的函数里条件跳转越界就报错（重复式按元素展开的问题修了以后，要非常大的函数才会遇到）。重做一个函数会重复 `stack_meta` 等副作用，需要先把这些改成可撤销；CI 上 collections_release 偶发一次：删掉的 100 个 map 值在 6 次收集后全部存活（整张旧表被引用）。本地复现不了；“退出中的线程的运行时帧留着旧地址”这个推测用模拟（退出线程在 finish 后停 50 ms）检验过，不成立。原因未明，测试改成隔一段再收 |
| D5 | 完成（2026-11-30）：逃逸分析不区分字段，`Filter { iter, pred }` 里闭包和指向调用方内存的切片迭代器并成一类，闭包捕获的变量因此上堆。现在逃逸分析之前，造了闭包的函数先做 copyprop、refprop，把装着闭包的聚合拆成字段，再从闭包值取环境指针时直接用造它时的环境（CAST_FN_ENV）。这样闭包值变成死代码，捕获的变量留在帧里。这一轮不把结果并进目标（`forward_dest` 会把值的生成挪过循环里变量的 StorageLive，破坏每轮新建的单元，两个 http 测试段错误过）。小向量上反复 `filter(..).count()`：290 → 80 ms；编译器自编的时间差在噪声内。新开关 `-d nopre`、`-d mirdump0` |
| D4（部分） | 2026-11-30：运行时根函数只剩一张表（`mir::build::RUNTIME_ROOTS`，代码生成也用它），补上了漏掉的 `gc_alloc_typed`、`gc_alloc_array`。懒构建的函数走完整管线还没做（和 D3 一起：内建 impl 的 shim、代码生成时才实例化的泛型） |
| D2 | 完成（2026-11-30）：`mir/check.navi`，`-d mircheck` 在每个 pass 之后检查：位置和操作数用到的局部变量都存在，跳转目标都存在，可达的块有终结符，用作下标的局部变量没有装箱，块不被两个函数共享。每个 pass 打一行汇总；`tools/test.sh` 带它编一遍编译器，有问题就失败。编译器（约 1 万个函数）和全部 tests/run 上都没有问题。常量被多个函数共享不算问题（操作数里是 `&Const`，没有 pass 能改） |
| D7 | 完成（2026-11-30）：内联按层进行，每层之前按被调函数当前的大小（下面几层已经内联进去以后）重新判断；原来量的是内联之前的大小，长过上限的函数仍被整个复制。标了 `#[inline]` 的函数保留原来的判断（迭代器适配器和驱动它们的方法要一层层内联），std 照 Rust 给 `Iterator` 的 `count`、`fold`、`for_each`、`any`、`all`、`find`、`position`、`sum`、`max_by` 等补了 `#[inline]`。编译器 16.4 → 14.1 MB（−14%），自编的 CPU 时间约 24 → 17–19 s；排序、迭代器链、闭包的基准不变 |
| D8 | 完成（2026-11-30、12-01）：`direct_templates` 去掉，模板字符串、print、常量就地读取总是直接降级（原来跟着逃逸分析的开关走，`-d noescape` 连降级都变）；`fmt::Spec` 的构造合成一个函数（原来三份）；`Builder.boxed` 和它的死分支删掉（没有地方再往里写）。另发现 `-d noescape` 早就坏了（e808273 上就有 130 个 tests/run 段错误，CI 不跑这个模式；已修，见下面 -d noescape 一行）。2026-12-01：模板和 select 里显式的 `Stmt::Box` 去掉。模板洞的值、`Piece` 数组、select 每个分支的结果槽和要发送的值都是普通的局部变量，取的是它们的地址，上不上堆由逃逸分析和 boxing 决定，同其他局部变量（要上堆时照 StorageLive 分配，循环里仍每轮一个新单元）。`Stmt::Box` 现在只由 boxing 生成（MIR 测试的 harness 手拼的除外）；构建器里看 `Local.boxed` 的两个死分支删掉。select 的调用（`rt::lang::select_cases`，以及内联后的 `rt::native::select_cases`）的逃逸摘要是给定的，同 Go（逃逸分析看 select 的操作数，不看之后才生成调用的 selectgo）：运行时在调用之后不留 case 数组和 case 指向的东西（第 1、2 层：Sender/Receiver、结果槽、要发送的值），这些东西指向的（第 3 层）进出通道，从第 3 层起逃逸。原来按运行时的代码算出来第 2 层就逃逸（`write_result` 经函数指针调用），槽总在堆上。每轮的分配（`NAVI_GC=off`，1M 轮）：`fmt::format(`x=${i} y=${i + 1}`)` 796 → 476 字节（`Piece` 数组留在帧里；值和闭包环境仍上堆：逃逸分析不区分字段，`Formatter::new` 读 `Spec` 的标量字段时把 spec 的指向类和输出的并成一类，Formatter 又经闭包调用逃逸，要像 Go 那样按类型忽略不含指针的值才能留住）；两个接收分支的 select 96 → 64，带 default 的发送分支 79 → 47（剩下的是通道自己的）。编译器 14281136 → 14281312 字节（`__text` +284）。自举 stage2 == stage3，`-d mircheck` 无问题，tests/run 在 `-d noescape` 下模板、select、print 的测试通过 |
| D1（部分）、运行时死锁 | 2026-11-30：D1 两步：`mir/cfg.navi` 集中后继块、可达、循环块和 Tarjan（输出逐字节不变）；“取了局部变量的地址”统一成 `Place::is_own_storage`（路径里没有解引用），boxing、copyprop 原来只看第一个投影，`&(*s.r)` 也钉住、装箱 `s`。共享的 IR 遍历还没做。另修了一个运行时死锁：持有对象锁的 G 分配时会开始一轮回收（拿运行时锁），而回收可能要等等着这把对象锁的 G（`may_assist` 早就为辅助排除了这种情况，开始回收的路径漏了）；`NAVI_DEBUG=gcminheap` 下 gc_weak 约六分之一的运行卡死（单态化 c408cc2 起，改变了分配时机）。现在照 Go 的 gcStart，持锁时不开始回收；`park_until` 等挂起函数也不再为锁地址数组分配（`park_on_few` 把地址复制进 G 的记录）。gcverify 下 collections_release 仍偶发（I2） |
| 逃逸分析的循环规则 | 完成（2026-11-30）：照 Go 的 loopDepth。MIR 的局部变量和块记循环深度（构建时按源码嵌套；内联的取调用点深度加上自己的，SROA 的字段随原变量，pass 新建的临时变量记 0，即最外层，只会多上堆）；深层变量的地址能被更浅的变量指到就上堆。原来只把具名变量和参数当作能把地址带到下一轮的东西，pass 在具名变量和临时变量之间挪值时就会错（D5 那次 http 段错误），还要平方级的 `cyclic_without`。`mircheck` 检查：变量不比声明它的块浅，循环里声明的变量深度大于 0；它当即发现编译器合成的循环（长数组的 `[x; N]`）没记深度、simplify 合并块记错深度，都已改。原来为绕开问题而在逃逸分析前不并入目标的 `propagate_early` 去掉了。tests/run/loop_cells.navi |
| 逃逸分析的核心（决定） | 2026-11-30：保留合并式（Steensgaard），不换成 Go 的有向流图。实测：`func (b *Buf) Set(x *T) { b.x = x }` 内联后、以及 `p := &b; p.x = &t`，Go 1.26 都把 `t` 放到堆上（通过指针的写入一律当逃逸），navi 现在都留在栈上；navi 照 Rust 大量用 `&mut self` 方法，照搬会让这些值都上堆。合并式的弱点（同一结构体里不相干的指针并成一类）由 D5 的提前拆分绕开。循环规则已照 Go（loopDepth）；逃逸分析依赖的假设由 `mircheck` 检查 |
| D6（小部分） | 完成（2026-11-30）：`Bin`/`Un` 有显式的 `checked`（程序写的 + - * 和取负检查溢出；编译器生成的计数、长度检查后的偏移不会溢出，不检查）。原来 copyprop 把 `pos == 0` 当作不会溢出（可删），ssagen 却对所有加减乘都加溢出检查；`a..=b` 换成半开区间时的 `b + 1` 显式检查（`..=usize::MAX` 仍 panic）。`Operand` 改枚举（大部分）未做 |

| D9 | 完成（2026-11-30）：MIR 的构造器（函数体、闭包、Debug/Display 的格式化闭包、内建 impl 的 shim、构造器 thunk、测试 harness）建完都过 `mir::build::finish_func`：i128 降级、`std::build` 的调用换成常量、逃逸分析看不到的函数把取了地址的局部变量装箱。原来 thunk、格式化闭包和 harness 不做 i128 降级，`std::build` 只对 `Program::build` 建的函数换（每次还把已有的闭包全部重扫一遍）。手拼函数用 `Func::add_local`/`add_block`。intrinsic 的性质合成一张表 `mir/intrinsic.navi`（后端是否内联生成、是否算普通运算、是否按类型生成、是否分配、逃逸摘要），原来代码生成、内联、逃逸分析、noheap 各有一份名字表。编译器的输出逐字节不变 |
| D1 | 完成（2026-11-30）：`mir/visit.navi`，照 rustc 的 MIR visitor：`Visitor` 看到每个位置及其用法（读、写、借用）、每个操作数、装箱和声明的局部变量；`Rewriter` 重建语句或终结符，映射位置、写入的位置、操作数、局部变量、类型、源码位置、块和闭包。boxing、copyprop（扫描和改写）、refprop、SROA、内联的复制、单态化、可达性遍历、去虚化的环境检查、MIR 校验器都改用它们（少了约 1000 行各自对语句、rvalue、终结符的 match）。单态化因此看到所有操作数里的函数常量（原来漏了二元运算、MakeDyn、switch、assert 里的）。编译器的输出逐字节不变。逃逸分析、后端的降级按种类各有语义，不套用 |
| D3、D4 | 完成（2026-11-30）：代码生成不再在优化之后造函数。单态化顺带造出：内建 impl 的 shim、构造器 thunk、后端不生成的 intrinsic 在 `std::rt::native` 里的实现（`copy<T>` 等）、每个由具体类型转成 `dyn` 的值的 vtable 方法；单态化期间才建的具体函数（shim 调用的）也加入管线。这些都过内联、copyprop、逃逸分析和 SROA。逃逸分析把 shim 当作它所实现的 trait 方法的 impl 登记（`Func::shim_for`），删掉手写的模型（Clone/Deref/Index 的结果、shim 转调各部分、“Debug 的 shim 留住 Formatter”）。编译编译器时代码生成原来还造约 490 个实例和 160 个 shim，现在是 0；`-d mircheck` 报告代码生成还造的函数（tests/run 全部为 0，`tools/test.sh` 用它编编译器）。万一还有，优化之后造的实例把取了地址的局部变量都放到堆上（同无逃逸分析）。编译器 14.05 → 14.09 MB（shim 和 `copy<T>` 被内联） |
| D6 | 完成（2026-11-30）：`Operand` 是枚举（`Copy(Place)`、`Const(&Const)`），常量不再带假的 `local_place(0)`；`Assert` 的长度和下标是 `bounds: Option<(len, index)>`，除零之类的断言不再假读局部变量 0。读位置、取常量经 `place()`/`constant()`（种类不对就是内部错误，原来会悄悄读到局部变量 0）。编译器的输出只有函数顺序变了 |
| C2 | 完成（2026-11-30）：SSA 操作的性质是一张表（`ssa::OP_INFO`，同 Go 的 opcodeTable；长度与操作数一致，新加操作不填就编译不过）：可 CSE、可移到别处、检查溢出、就地重算、调用（调用者保存的寄存器不保留）、有副作用、arm64 不动标志位；`pure`、`safe_anywhere`、`remat`、`is_call`、`has_effect`、`may_panic`、`keeps_flags_arm64` 都查它。支配树和循环深度缓存在 `ssa::Func` 上（同 Go 的 cachedIdom），改了块图的 pass 调 `invalidate_cfg`；`-d mircheck` 下取缓存时与重算的比较。两份 `loop_depths` 合成一份。编译器的输出逐字节不变 |
| C5 | 完成（2026-11-30）：只有一个寄存器分配器（Go 式的 `ssa/greedy.navi`），线性扫描、`-d oldregalloc`、`-d greedyonly` 删除（约 600 行）；原来带 phi 的块有非普通的前驱时退回线性扫描，现在 `split_critical` 连进带 phi 的块的边也拆开。`greedy::allocate` 拆成各阶段的函数（驱动 30 行，最长的阶段 76 行）。编译器的输出逐字节不变（arm64 和 x64） |
| G6 | 完成（2026-11-30）：std 内部的 `bytes` 模块放大小端读写（`be32`、`le64`、`put_be32`、`push_be16` 等），crypto、tls、HTTP/2、aes、aes_gcm、chacha20poly1305、x25519 原来各写一份；deflate 的长度、距离表和窗口大小在 `compress` 里一份（编码、解码各有一份）；tls、x509 的 `quote`、`vec_of` 去掉（用 `${x:?}` 和 `to_vec`）|
| I4（部分） | 2026-11-30：`wait_cleanup` 在 `NAVI_DEBUG=gcstw` 下约十分之一段错误，本机可复现：等待一两个对象锁的 G 醒来后经指向调用者列表的指针重新取锁地址，而 3ddd848 起这个列表在调用者的帧里，G 等待时栈被移动后指针指向旧栈。改成在 `park_on_few` 自己的帧里按值保存。Windows 的 “The handle is invalid”：失败的都是 `create_dir_all` 那一行，它把“已存在”当作正常情况；std 在失败的调用之后另调 `GetLastError()`，绿色线程在两次 C 调用之间可能换到别的 OS 线程（收集器校验模式下停住世界频繁），读到的是别的线程的错误码（6），于是“已存在”变成真错误。照 Go 的 asmstdcall：Windows 上每次 C 调用之后在同一线程上把 TEB 的 LastErrorValue 存进 G（`G::last_error`），std 读它（`std::rt::sched::last_error`），Winsock 的错误同样。macOS 上 gc_weak 的漏标（11-30 07:54）还没找到原因 |
| E4 | 完成（2026-11-30）：函数体外的路径查找一份（`resolve::lookup_path`：`::name`、`crate`、`self`、`super`，首段在模块及外围块模块、再是 crate 根、再是 prelude，然后逐个模块），navi lsp 的跳转和 navi doc 的链接都用它（原来各写一份，规则也不同：LSP 认任何 crate 名、只在 prelude 的类型命名空间里找）；std 的条目按路径查一份（`resolve::std_item`），lang item、lowering 用的 std 函数、shim 用的 std 函数、`rt::native` 原来各有一份逐段查找。驱动里两份按依赖排序的深度优先合成一个（`deps_first`）。`dflags::value` 遇到不在表里的名字是内部错误（原来拼错就悄悄为关）。没做：glob import 改工作表（名字解析不在编译的热点里）、LSP 补全的方法探查和类型检查共用 |
| I3 | 完成（2026-11-30）：`str` 的 `Pattern` 对 `F: FnMut(char) -> bool` 通用实现（同 Rust；在副本上调用，副本共享捕获的变量），带捕获的闭包也能当模式；`fn(char) -> bool` 由它覆盖。一致性检查已经能证明 `char`、`&str` 等不实现 `FnMut`（函数类型的内建 impl 只给闭包、函数项和函数指针），不需要另加否定推理 |
| -d noescape | 修复（2026-11-30）：原来每个程序都段错误。现在这个开关走同一条管线，只是运行时（`std::rt`）以外的函数不用逃逸分析的结论（取了地址的局部变量全上堆）；运行时仍按逃逸分析：它不得分配，除了本意要分配的（`&mut Chan { ... }`），两样都不能一刀切（先试了“运行时不装箱”，`new_chan` 就返回了帧里的地址）。tests/run 在这个开关下只有 `closures_noalloc` 失败（它检查的就是不上堆） |
| F5 | 完成（2026-11-30）：编译器生成的代码按名字调用或构造的 std 条目（字符串比较和哈希、切片比较、下标和哈希、select）集中在私有的 `std::rt::lang`（同 Rust 的 lang item），原来的 `str::str_eq`、`slice::eq_slices`、`mpmc::SelectCase` 等不再公开（`pub(crate)`；上一个 release 自举时按旧路径找，编译器的路径查找不看可见性，所以留在原处）。编译器只在 `rt::lang` 找它们。`fmt::Spec`、`Piece` 仍公开（在公开的 `Arguments` 里，同 Rust 的 `fmt::rt` 类型） |
| C7（部分） | 2026-11-30：每个函数的寄存器参数入口和 C 入口的符号名（`sym.r`、`sym.c`）在建组时算一次（原来每个调用点格式化一次）。`SymRef` 枚举和整数键不做：编译编译器时代码生成 0.5 s、链接 0.08 s，符号字符串不在热点里 |
| H6 | 完成（2026-11-30）：`Url` 是一个字符串加偏移（同 url crate：`scheme_end`、`username_end`、`host_start`、`host_end`、`path_start`、`query_start`、`fragment_start`，主机的种类和 IP 地址、端口另存），访问器切片，解析器边读边往这个字符串里写（不再每部分一个 `String`、路径段一个 `Vec<String>`、最后再拼），没有制表符和换行时不复制输入；setter 只改它那一段并移动后面的偏移（查询、片段、路径、端口原地改，凭据和主机重写 `://` 到路径之间那一段）。HTTP/1 和 HTTP/2 的服务端用 `Url::for_request(scheme, host, target)` 直接建请求的 Url，不再先格式化整串再解析（Host 头也不再复制）。百万次（M 系列 Mac）：解析 `http://example.com/` 889 → 361 ms，带凭据端口查询片段的 1930 → 780 ms，带 `..` 的 IP 主机 2051 → 833 ms，`mailto:` 402 → 205 ms；`set_query` 331 → 100 ms，`set_path` 492 → 171 ms；服务端建请求 Url 1719 → 548 ms。与旧实现逐项对比（一百多个输入、三百多个相对 URL、每个 setter）只有 `slice` 在无主机而路径以 `//` 开头（序列化里有 `/.`）时不同：原来路径之后的位置少算两个字节。`AsciiSet` 的 `add`/`remove`/`union`/`complement` 是 `const fn`（同 crate），URL 的编码集是常量 |
| G4 | 完成（2026-11-30）：照 Go 的 `net.Conn`、`SetDeadline`、`net.Dialer`、`http.Client.Timeout`。`net::Conn`（`Read + Write`、地址、三个 deadline 方法收 `Option<Instant>`、`close`），`TcpStream` 和 `TlsStream<C: Conn>` 实现它（TLS 转发地址和 deadline；`close` 先发 close_notify，给 5 秒，有写在等时不发，再关底下的连接，同 Go）。socket 的 deadline 是绝对时间，和 Rust 的每次超时并存取早的；改 deadline 叫醒正在等的读写（netpoll 的 `kick`，同 Go 的 netpolldeadlineimpl；Windows 上已开始的操作仍用开始时的）；过了点立即失败。`net::Dialer`（timeout、deadline、keepalive，按 Go 的 partialDeadline 分配各地址），`TcpStream::set_keepalive`。http 的 `NetStream` 是 `&mut dyn Conn` 加 ALPN，不再固定 TCP 或 TLS。客户端 `timeout` 在 h1、h2 都是整个请求（连接、握手、发送、响应头、响应体、重定向）的时间点，连接归还池子时清掉；`connect_timeout` 管 TCP 和 TLS 握手；新增 `tcp_keepalive`（默认 30 秒，同 Go 的 DefaultTransport）。服务端 `read_timeout`、`write_timeout` 改成 Go 的 deadline 语义，读请求超时不回应答。tests/run/net_deadline.navi、http_timeout.navi |
| E1（其余） | 评估后不做（2026-11-30）：编译器里的全局 static 大多是进程级的选项（目标、链接器、超时、计时、harness 参数），每个进程设一次；每次编译的状态（读过的文件、拆分编译的键、navih 预载）在编译开始时清空（A14、`split_prepare`、`navih::clear`），`Session` 结构体不改变行为。诊断带结束位置：LSP 已把诊断扩到起点所在的整个记号；要真正的范围得给每个 AST 节点加结束位置，收益小 |
| I1 | 完成（2026-12-01）：同 Rust，每个闭包都有自己的类型，只有不捕获变量的闭包（和函数）能当 `fn` 值；带捕获的当 `fn` 用是类型错误（“this closure captures variables, so it is not a fn value”）；if/else 两支是不同的不捕获闭包时合成 `fn`。先把源码移开：std 只在调用期间用的接口改泛型（`thread::spawn`、`catch_unwind`、`Condvar::wait_while`、`Once::call_once`、`OnceLock::get_or_init`、原子类型的 `fetch_update` 等），要存下来的改成 `&mut dyn FnMut`/`&dyn Fn`（`LazyLock`、`gc::add_cleanup`、`log::Builder::format`、`Distribution::map`、`js::Func`、http 的处理函数和 `Router`）；运行时的 `go`/`go_marker` 收 `&mut dyn FnMut()`（G 的入口），固定的入口是存放普通函数的 static（不分配）；编译器的 `par_for`、`fold_type`、AST 遍历等改泛型（递归的保留一份 `&mut dyn` 的实现），几十个闭包改成普通函数。编译器 +56 KB（更多闭包按类型直接调用、可内联），自编时间不变。tests/types/err/closure_fn.navi。编译器生成的格式化闭包（`fmt::Piece::Arg`）仍是 `fn` 值（编译器内部构造，不经类型检查） |
| F1 | 完成（2026-12-01）：`num.navi`、`num/ext.navi` 由 `tools/gennum.py` 从模板生成（`tools/gennum/*.in`，约 38 KB 模板生成约 700 KB），`tools/test.sh` 检查生成结果与提交的一致；各类型的拷贝没有走样（差异都是有意的：只有 u64 有 widening_mul 等）。`sync/atomic.navi` 也由它生成（`tools/gennum/atomic.navi.in` 写 AtomicBool、AtomicPtr 等，`atomic_int.in` 写每个整数原子类型），生成结果与原文件逐字节相同；之后 64 位的原子整数（I64、U64、Isize、Usize）的 fetch_add/fetch_sub 用 `word_add`（AtomicU64::fetch_add 单线程 1M 次 4.3 -> 2.1 ms，4 线程各 1M 次 252 -> 117 ms），32 位的仍用 CAS 循环（进位会让字的高位不为 0），AtomicUsize 不再有自己的代码 |
| C6 | 完成（2026-12-01）：`backend/lower.navi`（约 6500 行）拆成 14 个模块（pipeline、frame、blocklayout、emit_ssa/call/intrinsic/arith/mir、objdata、rtgen、parallel、fngen 等，最大 900 行）；`gen_ssa`、`ssa_value` 拆成按阶段、按种类的函数；主线程的函数也走 FuncOut + merge（一份放置代码）；运行时例程是 `RtRoutines`，与 `Machine` 分开。六个目标上编译器的输出逐字节不变。之后（2026-12-01）符号命名也只剩一种：主线程的函数（rtgen）和工作线程的一样，字符串、位置用占位符（`%S<k>`、`%L<k>`）、C 符号记在函数的 FuncOut 里，由 merge 统一给 `_navi_str<N>`、`_navi_loc<N>` 和编号、声明 C 符号（`Gen.worker`、`locs`、`file_sym`、`file_name_sym` 删去；跨函数共用的位置改为每个函数各取一次；gen_data 里 vtable 引用的 extern 函数用 `declare_externs` 声明）。可执行文件在 macos-arm64、linux-x64、linux-arm64、macos-x64、windows-x64、js-wasm32 上逐字节不变；单独编译的 crate 的对象（缓存里的 .lib）中位置符号的编号顺序变了（merge 按名字合并，结果不变） |
| H4 | 完成（2026-12-01）：std::cli 的 builder 方法都是 `&mut self -> &mut Self`（原来按值，每次调用深拷贝整个 Command）；`ValueParser::of::<T: FromStr>()`/`value_parser::<T>()`，解析失败在解析时按 clap 的格式报 FromStr 的错误；派生按字段类型生成解析器。100 个参数的 Command 建 1000 次约 2 s → 0.05–0.09 s |
| I2 | 关闭（2026-12-01）：`collections_release` 在 js-wasm32 和原生各模式下都不再复现（本机原生 160 次、wasm 10 次）；当时运行时的 spawn/catch_unwind 把闭包当 `fn` 值传，I1 之后不再如此，栈移动后的陈旧指针（I4）也已修 |
| &str 作 &dyn | 修复（2026-12-01）：同 Rust，只有大小确定的值能放到 `&dyn` 后面；原来 `&str`、`&[T]` 能转成 `&dyn Trait`，长度丢失（运行时错或 SIGBUS，serde 的错误路径就这样崩）。serde 的 `Expected` 实现在 `&str` 上（同 serde），调用处传 `&"..."`。tests/types/err/unsized_dyn.navi |
| C8（编码器） | 完成（2026-12-01）：每个架构一个编码模块，`enc/arm64.navi`（按手册的编码类：`add_sub_imm`、`logical_shifted`、`move_wide`、`bitfield`、`data1/2/3`、`ldst_uimm/imm9/reg/pair`、原子、分支、浮点、SIMD 和加密，外加链接器要的 `patch_branch26/page21/pageoff12`）和 `enc/amd64.navi`（`Inst`：前缀、REX、操作码、ModRM/SIB 和位移、立即数，各组的操作码和 /digit 常量）。后端（原来手写的 `r3`、`ldr_scaled`、`rex`/`modrm_mem`，和 Machine 里一百多处直接写的指令字）和汇编器（原来自己的 `Enc`、位掩码、条件表）都经它编码。汇编器补了后端用到的指令（arm64 的浮点、`casal`/`ldaddal`/`ldaxr`/`stlxr`/`ldar`/`stlr`、`br`/`blr`/`brk`、`sbfm`/`ubfm`/`extr`；amd64 的标量 SSE、`cqo`、`xchg`、`lock cmpxchg`/`xadd`、`movsxd`、`bsf`、`bt*`、经寄存器或内存的 call/jmp/push），tests/asm 的 arm64 197 条、amd64 202 条与 clang 一致，即后端的编码也有了基准。编译器在五个目标上、std 的全部 .s 汇编结果与改前逐字节相同 |
| C8（链接器） | 完成（2026-12-01）：四个链接器移到 `link/`（`macho`、`elf`、`pe`、`wasm`），共用的放在 `link/mod.navi`：小端读写和对齐、导入表（`Imports`）、每个符号定义与否和地址（`Syms`：格式排好节以后按各 obj 节的地址算出，引用导入的指向其存根）、代码重定位按种类打补丁（`patch`，arm64 的字段经 `enc::arm64`）、数据里的指针交给格式（`relocate` 返回 `DataPtr`：Mach-O rebase/bind、ELF 的 RELATIVE/符号重定位、PE 的基址重定位）、导入存根（`put_stub`）、DWARF 节。各格式自己的（头、加载命令、导入表、代码签名、.dynamic、unwind 表）留在各自文件，原来 500–680 行的 `link` 拆成按阶段的方法（Mach-O：`new_macho`、`lay_out`、`relocate`、`linkedit`、`load_commands`、`contents`、`sign`；ELF：`dynamic_symbols`、`sections`、`lay_out`、`relocate`、`dynamic`、`debug_and_symbols`、`write`；PE：`text_and_data`、`idata`、`unwind`、`lay_out`、`import_tables`、`relocate`、`base_relocs`、`symbols`、`write`；wasm 同样），最长的约 145 行（Mach-O 的加载命令）。`_start` 和 PE 的入口代码经 enc 生成，引用的位置由生成时记下（原来是手写的字节和 23、28、10、15… 这样的偏移）。目标文件写出器（elf、coff）和 dwarf 的字节辅助函数也改用这一份。五个目标（及 android-arm64）的编译器、测试程序（含 `#[link]` 的、`-s` 的）和 wasm 模块逐字节相同 |
| C3 | 完成（2026-12-01）：内存桥删除，所有操作都是原生 SSA op，每族一次提交（闭包 946cbb4 之后）：defer 记录在 SSA 里填写（`DeferRec` 是帧里记录的地址，代码、上下文、参数和结果字节数、位置（`CallerLoc` 或位置符号的 `SymAddr`）、参数都是 `Store`/`Move`，`Defer` 只把记录链入帧的链表，不再算调用）；经函数指针的 C 调用是 `CCall`（参数是 SSA 值，各一个字，整数按符号扩展到 64 位、可变参数的 f32 提升为 f64；Machine::call_c 降级）；extern fn 和运行时的 C ABI 例程（save/resume/swap_context、scan_heap、abort）也是 `CCall`，#[asm] 函数按普通 `Call` 调用，alloc_array 是 `AllocN`，run_defers 是 `RunDefers`；寄存器和运行时数据是 `FrameAddr`、`StackPtr`、`GetG`（带内存）、`SetG`、`SpillRegs`、`SymAddr`，js-wasm32 的 `MemCopy`/`MemFill`，原子操作 `AtomicLoad/Store/Add/Cas`（不再是调用；arm64 无 LSE 时循环原来用 x5-x7，即可分配的寄存器，改用 x14、x17）。纯 intrinsic 原来 ssagen 和 intrinsic_body 各写一份，现在只有 ssagen 的 `intrinsic`。删除 `ssa_bridged`、帧里的桥区域、`intrinsic_body`、`c_call_body`、`push_defer`、MIR 操作数上的旧辅助函数（`place_addr`、`load_scalar`、`load_val`、`store_operand` 等）和 `Closure`、`Intrinsic` 两个 op（编译器净减约 290 行）。RA、RM 不再作任何 op 的临时寄存器（Move 的源、内存里的调用参数、AddC 的进位、返回时读结果改经 I1，读枚举变体从地址所在寄存器读，写屏障的地址放 BASE），作为调用破坏的寄存器交给分配器：amd64 整数可分配寄存器 5 → 7（r10、r11），arm64 19 → 21（x10、x11）。编译器二进制：macos-arm64 14,425,936 → 14,281,136（-1.0%），linux-x64 15,835,072 → 15,587,240（-1.6%），windows-x64 15,739,913 → 15,499,055（-1.5%）；自举构建时间在噪声内（无缓存约 10.4–11.4 s → 9.9–10.9 s）。每次提交：stage2 == stage3、tools/test.sh 203 项和 wasm 106 项全过、六种运行时模式全过（gcminheap 下 `collections_release` 偶发失败，改前的编译器 30 次里也失败 1 次）、x64/windows/wasm 交叉编译；最后一次另在 Rosetta 下跑 macos-x64 的 tests/run 135 个文件全过，x64 编出的编译器再编自己逐字节相同 |
| C4 | 完成（2026-12-01）：`Machine::info` 返回 `TargetInfo`（架构名、是否 wasm、栈图的指令单位、函数对齐、直接调用的参数寄存器和寄存器返回的字数、入口处参数相对 SP 的位置、寄存器分配器的寄存器、造常量是否改标志位、哪些操作保留标志位、`arith_ovf_imm`/`arith_ovf32` 有无、循环是否轮询、C ABI 的参数寄存器数），原来按 `code_unit == 4` 当 arm64（8 处）、`tgt.wasm`、`o.arch` 字符串（函数对齐、C 入口能收的参数个数）判断的地方都改用具名字段，`TargetConv` 只剩操作系统的约定（C 前缀、write、os）。`backend/abi.navi`：类型的字分类只有一份（`class`；原来 ssagen 的 `class_of` 和发射器的 `ssa_words` 各一份），参数怎么传（`params`：类别、大小、首个参数寄存器、出参区偏移；调用方和被调用方同一个函数），寄存器返回的字数（`ret_words`），函数签名 `Sig`（每个函数算一次，入口、morestack 前后的溢出、Arg、返回都读它，替代 `ssa_pr`），每个调用一个 `CallDesc`（种类：闭包、虚调用、#[asm]、直接、C；各参数的类别，ssagen 按它造参数的字；每个 SSA 参数一个槽：寄存器、sp+off 处的字、拷过去的地址或清零的常量、vtable、被调者的代码和上下文、C 字；结果的字数、被调符号、方法槽和 dyn 键；C 调用另有各参数的 C 类型、extern 函数、sys、结果种类和扩展），defer 记录一个 `DeferDesc`（各参数偏移、大小、指针字、dyn 键）。调用 op 的 aux 就是描述符（`Aux::Call(&CallDesc)`、`Aux::Defer(&DeferDesc)`），发射器不再重走 MIR 调用的操作数、按个数消费参数；闭包代码和 vtable 的 aux 是符号；`Aux::Term/Stmt/Rv` 删除；`-d ssacheck` 检查调用的参数个数等于槽数。仍读 MIR 的：帧里调用结果缓冲区和出参区的大小（`call_buffers` 按所有 MIR 调用算，包括内联展开的 intrinsic，改按 SSA 调用会改变帧大小），常量的 `Aux::Cnst`。两次提交编译器的输出都逐字节不变（新旧编译器编出的五个平台的编译器、js-wasm32 模块）；每次 stage2 == stage3；tools/test.sh 203 项和 wasm 106 项全过 |
| I4 | 修复（2026-12-01）：gc_weak 偶发的漏标（11-30 macOS、12-01 CI linux-x64，本机复现不了）：新 G 的入口（`go_on` 里 `(*g).entry = f`）是运行时对 G 记录的无写屏障写入；并发标记已扫过（或还没扫到而后复用的）G 记录时，入口指向的闭包（I1 之后是堆上的闭包值，之前是闭包的环境）若别处已不引用就被漏标。照 add_cleanup、try_call 的做法，写入后若在标记就着色这个字段 |
