# 运行时的规则

运行时（`std::rt`）有几条普通代码没有的规则。以前它们只写在各处的注释里，违反了往往表现为很少出现的漏标或崩溃。这里把它们集中写下，并写明由什么检查。

## 1. 哪些代码不许分配 GC 内存

| 在哪里运行 | 原因 |
|---|---|
| 调度记录（g0：M 的调度循环、`systemstack`、poller、sysmon） | 收集器不扫描它们的栈 |
| 停住世界的 G（`stop_the_world` 到 `start_the_world` 之间，收集器在内） | 分配可能触发一次收集，等待自己 |

容易踩到的地方：

- 取了地址、地址又传出去的局部变量（包括传给 C 的指针参数）会被逃逸分析放进堆上的单元。g0 上要用 C 内存（`calloc`），见 `os_cond_wait_ns` 的 timespec。
- 被逃逸的闭包捕获的变量，在声明处就成为堆上的单元。在停住世界时声明、要给闭包用的变量，改在世界恢复后再声明一份，见 `gc::start_cycle`。
- 阻塞的 C 调用：进入时可能要为回调准备 G 记录，这是一次 GC 分配。运行时自己的输出（`native::put`、`put_u64`、`put_hex`、`fatal`）因此用不算阻塞的写。
- 泛型的 trait 调用（如 `!=` 落到 `PartialEq::ne` 的默认实现）：检查不知道最后调到哪个实现。运行时代码直接比较字节，见 `native::bytes_are`。

检查：

- **运行时**：分配器每次离开快路径（大约每个 span 一次）时检查，在 g0 上或由停住世界的 G 分配，立即 `fatal`（`gc::allocation_allowed`）。
- **编译时**：函数标 `#[forbid(heap)]`（`docs/effects.md`，原来的 `#[noheap]`），编译器在逃逸分析和装箱之后检查它和它调用的一切（`mir/effects.navi`，同 Go 的 `//go:nowritebarrierrec`）：装箱局部变量、调用分配器或 `alloc`/`alloc_array`、经函数值或 `dyn` 调用，都报错，并给出调用链。只通向 panic 的代码不算（程序在那里结束）；代码生成器生成的内建实现（shim）看不到。已标注：`poll_loop`、`sysmon_loop`、`mloop`、`find_runnable`、`run_timers`、`release_locks`、`exit_g`、`os_cond_wait_ns`、`stop_the_world`、`start_the_world`。

上一个 release 的编译器不认识 `#[forbid]`，忽略它；stage2 起检查。

## 2. 生成的代码使用的运行时布局

G 和 M 中生成的代码读写的字段，偏移由编译器按字段名从 `std::rt::sched::G`、`M` 的布局取得（`backend::machine::RT_ABI`，`codegen.navi` 的 `find_rt_abi`）。改名或删掉这些字段时编译报错。G 的第一个字必须是栈界限 `guard`：序言和循环检查直接和那里比较。

## 3. 收集器的校验

- `NAVI_DEBUG=gcverify`：每次并发标记结束时，从已标记的对象重扫，报告漏掉的对象和指向它的已标记对象。
- `NAVI_DEBUG=gcverify=2`：同 Go 的 checkmark（docs/precisestops.md）：标记结束时停住世界，把标记放到一边，只从根（各个栈、static、cleanup 的参数，全部精确）重新标记；重标到而并发标记没有标的对象报出来，顺着"是谁标到它的"往上找到链的起点：一个栈字（哪个 G、哪个函数的帧）、static，或者一个已标记的对象（缺了写屏障），然后致命错误；最后标记恢复原样。不再从所有已标记的对象重扫（那会把标记期间分配、已经死了的对象指到的东西也报出来）。目前仍有一类误报：调用区里寄存器参数的槽（被调函数没有存进去时是旧值，调用方的位图却算它活着），见 docs/precisestops.md。
- `NAVI_DEBUG=stopcons`：停在 morestack 或循环轮询处的 G，桩保存寄存器的区域整块扫描（docs/precisestops.md 之前的做法），用来判断一个问题是不是入口掩码或轮询掩码造成的。
- `NAVI_DEBUG=gcroot`：每次并发标记结束时（世界停住），按收集器扫描的同样方式走每个停住的 G，栈图说在当前调用点活着的字和保存的寄存器若指向未标记的对象，就报告（G、函数、pc、第几个字或寄存器）：漏掉的根。不看调用区（寄存器参数的保留槽可能是旧值）和没有自己位图的调用点（轮询等，函数位图的字都算活）。没有 gcverify=2 那样的误报：只看精确的部分。2026-12 那次 `scan_saved` 把停住的 G 当成"切走的 G"扫描的错误，用它一次运行就能报出 `Parser::postfix` 的保存寄存器 7。
- `NAVI_DEBUG=gcslowmarkers`：每个后台标记线程扫完一批就睡 5 毫秒，像在 CPU 全被占满的机器上（CI）操作系统很少运行它们一样。这时得由分配辅助把标记做完、结束标记，堆才不会超过目标（`tests/run/gc_pacer.navi`）。2026-12-05 之前，标记线程把一批剩下的灰对象留在自己手里，不在一批之中也算"忙"，辅助拿不到也结束不了标记，每轮都分配到目标的 1.5 倍才强行结束（这个开关下堆到 439 MiB，CI 上偶尔 342～350 MiB）。现在每批结束、可以被抢占之前，剩下的交回公共池；只有正在一批之中的标记线程算忙（`BUSY_MARKERS`，同 Go 的 `work.nwait`）。
- `NAVI_DEBUG=gcevents`：收集器和调度器的最近事件（周期开始、标记结束、每个 G 被扫描时走的路径和它的状态、为停世界停在 morestack 里的 G、栈移动），所有线程写进一个环（开启时才分配，8192 条），致命错误和意外信号时打印（同 Go 的执行跟踪的"飞行记录器"）。关闭时只在这些慢路径上多一次标志判断。
- `NAVI_DEBUG=clobberdead`：收集器把一帧在当前调用点死了的指针字（调用区除外）改写成 `0x7eadde…` 加字的序号，没有活指针指到、栈图也不说活的栈对象（docs/stackobjects.md）的指针字改写成 `0x7eadde…8000` 加字的序号，之后读它的代码就在那里出错（同 Go 的 -clobberdead），用来验证栈图的活性和栈对象的可达性。改写的栈对象记进 `gcevents` 的环（哪个函数的）；加 `objtrace` 时每个都打印到标准错误（地址、字数、函数里的 pc，`tools/symbolize.py` 可以换成名字）。
- `NAVI_DEBUG=stackobjwhole`：栈对象不论是否被指到一律扫描（docs/stackobjects.md 之前地址交给过别处的局部变量一直算活），用来判断一个问题是不是栈对象的可达性造成的。`stackobjwhole=名字`：只扫描名字含"名字"的函数的（`~名字`：不含的），二分是哪个函数的栈对象本该被指到。
- `NAVI_DEBUG=staticwhole`：静态区整段保守扫描，结束标记时停世界再扫一遍（docs/statics.md 之前的做法；v0.0.12 编出的程序没有静态区的位图，也是这样），用来判断一个问题是不是静态区的位图或写屏障造成的。
- `NAVI_DEBUG=rtwhole`：运行时（`std::rt`）的帧整帧保守扫描，保存的寄存器都当指针（docs/rtframes.md 之前的做法），用来判断一个问题是不是运行时某帧的栈图造成的。`rtwhole=名字`：只整帧扫描名字含"名字"的运行时函数（`~名字`：不含的），二分是哪个函数。
- 编译器的 `-d keeptemps`：保留交给子进程的文件（`compile-crate` 的 spec、宏程序的请求）和 `navi test` 编出的测试程序，并打印位置，可以单独重跑出问题的那一个（`navi compile-crate <spec>`，同一个 `NAVI_STD`、`NAVI_CACHE` 换成空目录）：GC 压力下的偶发错误一次只要一两秒。
