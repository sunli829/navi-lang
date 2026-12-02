# 调用栈（设计）

## 目标

- panic、致命错误、死锁时打印调用栈，写明函数名和文件:行，所有目标都一样（同 Go）。
- 运行时自己就能把代码地址换成函数名和行号，不需要 `tools/symbolize.py`、lldb 或 DWARF。
- 内联进来的函数也列成单独的一帧（同 Go 的内联树）。
- `navi build -s` 把这些信息连同 DWARF 一起去掉，用来缩小二进制；去掉后程序照常运行，只是调用栈里没有名字。
- js-wasm32 的"导出函数阻塞"报错（`docs/effects.md` 第 4 步）改用同一份信息，不再由 JS 解析 name 段。

## 现状

- panic 只打印位置和消息：

```
thread 'main' panicked at pn.navi:1:34:
index out of bounds: the len is 1 but the index is 5
```

- 死锁只列出各帧的返回地址（十六进制），要用 `tools/symbolize.py` 对着二进制换成名字。
- 原生二进制默认带 DWARF（函数和行号，`-s` 去掉），只给调试器用，运行时不读。wasm 不带行号，只有 name 段（符号名，没有模块路径）。
- 运行时有一张按代码地址排序的表 `_navi_ftab`：每个函数的起点、长度和栈图（栈上哪些位置是指针），GC 扫栈和栈搬移靠它。它只收有栈图的函数，没有名字和行号。
- 内联时，内联进来的代码保留被调函数的位置（文件:行），但不记录"它是从哪次调用内联进来的"。

## 和 Go 的关系

Go 的 pclntab 把栈图、帧大小、函数名、行号、内联树放在一张表里。Go 展开栈要查每个位置的帧大小，所以整张表都去不掉，`-ldflags="-s -w"` 只能去掉符号表和 DWARF。

navi 的函数都有帧指针链，展开栈不查表，所以分成两部分：

- **栈图部分**（已有的 `_navi_ftab`）：运行必需，总是在。
- **名字部分**（新加）：函数名、行号表、内联树，只给人看；`-s` 去掉。

两部分共用"代码地址 → 第几个函数"这一步查找，不建两套索引。

## 用户看到的

panic（默认只列出 panic 的那个线程，同 Go 的 `GOTRACEBACK=single`）：

```
thread 'main' panicked at pn.navi:1:34:
index out of bounds: the len is 1 but the index is 5

thread 1 [running]:
pn::inner(...)
	/tmp/p16/pn.navi:1
pn::outer()
	/tmp/p16/pn.navi:2 +0x1c
pn::main()
	/tmp/p16/pn.navi:4 +0x18
```

- 标题是线程的编号（`std::thread::ThreadId`，主线程是 1）和状态；叫"线程"不叫 goroutine，和 panic 的头一行（`thread 'main'`）、`std::thread` 一致。
- 每帧两行：函数的完整路径，下面是文件:行（同 Go）。`(...)` 表示这一帧是内联进来的；`+0x1c` 是返回地址在函数里的偏移（wasm 没有）。
- `std::rt` 的帧（panic 机制、调度器）不列；`std` 其余的照列（`Vec::index`、`Option::unwrap` 这些对找问题有用）。
- 头两行和现在一样（Rust 的写法），调用栈接在后面。`catch_unwind` 接住的 panic 也打印（同 Rust 的 panic hook：打印发生在 panic 的时刻，那时还不知道会不会被接住）；`navi test` 里这些输出照旧被捕获，只在测试失败时显示。

致命错误（栈溢出、内存不足、运行时的 `fatal`）同样打印当前线程的调用栈。

死锁（同 Go，列出所有线程，带等待原因，原因来自第 4 步加的 `G::reason`；报错的第一行原来写 goroutine，改成 threads）：

```
fatal error: all threads are asleep - deadlock!

thread 1 [receiving from a channel]:
std::sync::mpmc::Receiver<T>::recv()
	std/src/sync/mpmc.navi:612 +0x40
app::main()
	/home/u/app/src/main.navi:9 +0x2c
```

`NAVI_TRACEBACK` 环境变量（同 Go 的 `GOTRACEBACK`）：

| 值 | 效果 |
|---|---|
| `none` | 不打印调用栈 |
| `single`（默认） | 只打印出事的线程 |
| `all` | 打印所有线程 |
| `system` | 所有线程，加上 `std::rt` 的帧 |

js-wasm32 阻塞的报错改成：

```
dozes blocked (sleeping) in a call from JS:
std::thread::sleep()
	std/src/thread.navi:292
export_lib::nap()
	/home/u/export_lib/src/lib.navi:271
export_lib::dozes()
	/home/u/export_lib/src/lib.navi:280
  export it with #[wasm_export(promise)], which returns a Promise
```

### 加了 `-s` 之后

- 名字部分、DWARF、wasm 的 name 段都去掉。
- panic 的头两行不变（位置是编译时写进去的，不靠这张表）；调用栈每帧只打印代码地址：

```
thread 1 [running]:
	pc=0x100003f2c
	pc=0x100003f80
```

- wasm 的阻塞报错只说函数名和等待原因，不列帧。

## 表的内容

名字部分放在 `_navi_ftab` 后面（头里多一个偏移，0 表示已去掉），按函数编号对应：

1. **函数项**：每个函数一项，记函数名的偏移、所在文件、行号表的偏移、内联树的偏移。`_navi_ftab` 改为收录所有函数（没有栈图的，栈图偏移写成"无"），名字部分才能按同一个编号找到它们。
2. **名字**：所有函数名拼在一起（完整路径，如 `std::sync::mpmc::Receiver<T>::recv`；泛型实例写参数名，不写具体类型，同 Go）。
3. **文件表**：文件路径。std 的写成 `std/src/...`，项目里的写成相对项目根目录的路径（同现在 panic 位置的写法）。
4. **行号表**：同 Go 的 pc-value 表，按代码偏移递增，每行用变长整数记"偏移增量、行号增量"，换文件时另记文件号。查一个返回地址时从函数开头往后扫到它为止，只在打印调用栈时用，不需要更快。wasm 上偏移是块号（返回地址本来就是"函数号 << 16 | 块号"）。
5. **内联树**：同 Go。每个函数一张表，每个节点记被内联的函数名、父节点、调用所在的行；再有一张 pc-value 表，记每段代码属于哪个节点（-1 是函数自己）。打印时，一个返回地址先列出它所在的内联节点，再沿父节点一层层往外，最后才是函数自己。

编译器一侧：

- 后端现在只在要 DWARF 时记录行号（`note_line`，每条带位置的 SSA 值一行）；改成不加 `-s` 时总是记录，wasm 也记录（现在 wasm 关着）。
- 内联（`mir/inline.navi`）给每次内联记一个节点（被调函数、父节点、调用位置），内联进来的代码的位置带上节点号。现在的位置是一个整数（同文件的直接存，别的文件经 `Func::ext` 间接）；带节点号的位置都走 `ext`，`ext` 的每一项加一个节点号。
- 表在 `gen_data` 里生成，合并（`merge.navi`）时和 `_navi_ftab` 一样整体重做；单独编译的库在构建缓存里已经存了行号和函数范围（`libcache`），再加上内联树。
- wasm 的 name 段改写完整路径（浏览器的调试工具也能看到），`-s` 时不写。

运行时一侧：

- 打印调用栈时不分配 GC 内存，写到 C 内存的缓冲里再输出（同现在死锁报告和测试输出捕获的做法）：panic 可能发生在内存不足或调度器上。
- 沿帧指针链走（同 `dump_goroutines`）；其他线程的从它保存的 `fp`、`pc` 开始；正在运行的线程（`all` 时）只写名字和 `[running]`，不列帧（同 Go 的做法：它们的帧随时在变）。
- 最多列 100 帧，中间省略时写 `...additional frames elided...`（同 Go）。

## 体积和开销

现在编译器本身 14.5 MB，其中 DWARF 1.1 MB（行号 0.6 MB）；`-s` 后 13.4 MB。函数约 1.1 万个。

估计名字部分约 1 MB：函数名约 0.4 MB，行号表与 DWARF 的行号相当约 0.5 MB，内联树和函数项约 0.1 MB；占二进制约 7%（Go 的 pclntab 一般占 20%–30%）。实现第一步后用编译器和一个小程序实测，写进本文。

- 编译时间：原生默认构建现在就记录行号（DWARF），多出来的只是生成表和内联树，预计看不出差别；wasm 多了行号记录，要量。
- 运行时：只在打印调用栈时查表，平时没有开销。

## 分步计划

1. **表和 panic 的调用栈**：`_navi_ftab` 收录所有函数；名字部分（函数项、名字、文件、行号表），先不带内联树（内联进来的代码先算作外层函数的一行）；panic、致命错误打印调用栈，`NAVI_TRACEBACK`；死锁报告改为带名字和等待原因；`-s` 去掉名字部分。测试：`tests/run` 里检查 panic 输出的调用栈（函数名和行号）、`NAVI_TRACEBACK=none`、`-s` 构建的输出只有地址；实测体积。（2026-12-01 完成。和上面不同的地方：`_navi_ftab` 不用改成收录所有函数：会调用别的函数的函数都有栈图，已经在表里，栈上作为调用者出现的只有它们；汇编写的运行时入口（线程起点等）不在表里，`system` 时显示为 `?()`。名字部分的位置放在表第一个字的高 32 位（低 32 位是条目数）：v0.0.10 编出的 stage1 的表那里是 0，运行时就当作没有名字。名字部分由 merge 在合并后生成（`merge::names_part`），来源是后端为 DWARF 记录的函数范围和行号（原生默认就记录）。方法的名字改成 `模块::Type<T>::m` 和 `<Type as Trait>::m`（原来是 `模块::impl::m`，编译期报错里的调用链也跟着变）。`NAVI_TRACEBACK=all` 时的其他线程、死锁、`navi test` 超时都用 `sched::print_threads`；没有名字部分时照旧先打印 `mstart at`，给 `tools/symbolize.py` 用。实测：编译器 14.48 MB → 15.13 MB（+4.5%），一个小程序 558 KB → 575 KB（+3%）；`-s` 时和原来一样大。测试：`tests/run/traceback.navi`（帧和行号、`none`、`all` 时另一个线程和它的等待原因、`system`、`-s` 只有地址），`tests/run/fatal.navi` 的死锁带线程的等待原因和 `main::main()`；`tools/test.sh` 跑 `tests/harness` 时设 `NAVI_TRACEBACK=none`（调用栈里有线程号和完整路径）。）
2. **内联树**：内联记录节点，位置带节点号，表里加内联树，打印时展开内联帧。测试：panic 发生在内联进来的函数里（含 std 的 `Vec::index`），内联的帧和调用位置都列出来；`#[track_caller]` 的照旧报调用处。（2026-12-01 完成：MIR 的 `Func::inl` 是内联树（被调函数、父节点、调用位置），内联进来的代码的位置都经 `Func::ext` 记下节点号（`ext` 的项改为文件、位置、节点）；被调函数自己已有的内联树接在新节点下面。`#[track_caller]` 的函数不建节点（它的位置就是调用处）。后端的行号行带节点号，函数范围带内联树（文件和行），经目标文件、构建缓存（格式 `navilib3`）和 merge 到名字部分：行号程序在节点变化时记下新节点，每个函数的内联树只留有代码属于它的节点（和它们的祖先；优化掉的内联调用不留，这一项把程序和树从 0.91 MB 减到 0.52 MB）。打印时一个返回地址先列出它所在的内联调用（`name(...)`，没有偏移，同 Go），再沿父节点往外，最后是函数自己。代价：内联的每一份各有自己的 panic 存根（原来同一位置的检查共用一个，现在共用的话调用栈会指错内联路径；同 Go，每处一个），编译器的代码多 1.9%；`-s` 时存根仍按位置共用。试过让检查改为传一个静态 Location 的短调用：代码少 13%，但每处多一条 Location 记录和符号，整个文件反而更大，没有采用。实测：编译器 15.18 MB → 15.73 MB（比加调用栈之前的 14.48 MB 多 8.6%），小程序 575 KB → 592 KB；`-s` 的小程序和原来一样大。测试：`tests/run/traceback.navi` 的 `inlined_frames`（两层内联，各在自己的行），`fatal.navi` 的死锁列出内联的 `SyncSender<T>::send(...)`。）
3. **wasm**：同一张表在 wasm 上生成（行号按块号）；阻塞报错由 navi 自己按表写出帧（交给 JS 的是文本），JS 不再解析 name 段；name 段写完整路径，`-s` 时不写。测试：`tests/wasm` 里 panic 的调用栈，`export_lib` 的报错带完整路径和行号。（2026-12-01 完成：wasm 的后端原来不记录行号和函数（"模块里没有 DWARF"），现在和原生一样不加 `-s` 就记录（链接器仍不写 DWARF）；行号表的偏移是块号，返回地址的块号减一落在调用所在的块。表第一个字的两半按 u32 读（wasm 上 usize 是 32 位）。调用栈的输出多了一个去处：C 内存里的一段文本（`traceback::TO_TEXT`），阻塞的报告用它从说明等待原因的函数写到导出函数的包装函数（或 `handle_events`）为止，交给 `js_event_stuck`；JS 只拼上原因和提示。格式和 panic 的调用栈一样（每帧两行）。实测 `tests/wasm/export_lib`：2.22 MB → 2.31 MB（+4%），`-s` 时 2.17 MB（name 段也不写）。测试：`tests/wasm/export_lib` 的 `dozes`、`waits` 的报错带完整路径和行号，`tests/wasm/js.navi` 的 `blocking_func`。）

每一步跑全部测试、wasm 测试、自举定点，量编译器自举的时间和二进制体积。

## 源文件的路径（2026-12-01，用户选了 Rust 的做法）

程序里出现的源文件路径（panic 的位置、`#[track_caller]` 的位置、调用栈、行号表）照 Cargo：项目里的文件写成相对项目（workspace）根目录的路径（`src/main.navi`、`member/src/lib.navi`），项目外的依赖写成 `crate名/...`，std 照旧是 `std/src/...`；二进制里不带构建机器的目录。只改写进程序的路径（`util::display_path`，在 `units` 里按项目根目录和各 crate 的目录设置），编译期报错、LSP、fmt 仍用文件的实际路径。DWARF 的编译目录（comp_dir）是项目根目录，调试器据此找到源文件（同 Rust：不加 `-s` 时这是二进制里唯一的本机目录）；单独编译的一个文件照旧用命令行给的路径。测试：`tests/run/traceback.navi` 的 `project_paths_relative`（panic 位置是 `src/main.navi`，`-s` 的二进制里没有项目目录）。

## 段错误（2026-12-02，照 Go）

访问不该访问的内存（SIGSEGV、SIGBUS）、x86 的 `INT_MIN / -1`（SIGFPE），Windows 上没有被处理的访问违例、非法指令、整数除零或溢出异常，都打印 `fatal error: unexpected signal (...)`、出错地址和 pc、出错线程的调用栈（从出错的函数起；`NAVI_TRACEBACK=all` 时还有其他线程），然后以 2 退出（同 Go）。原来进程被信号杀掉，什么也看不到（如 CI 上 `c_callback` 那次 SIGSEGV）。处理函数是 `extern "C" fn`（`rt::signal` 的 `on_signal`、`on_exception`、`on_unhandled`），照 Go 的 gsignal 运行：每个 M 有一个 gsignal（G 记录和 128 KB 的栈，都在 C 内存里，收集器不知道它们），编译器按路径认出这几个函数，给它们的 C 入口生成另一种写法：G 寄存器设成 M 的 gsignal，已经在它的栈上（Unix 的信号栈就是这块，`sigaltstack`）就接着往下用，否则切到栈顶；不走 `cb_enter`/`cb_exit`，不拿运行时的锁，不分配。（std 现在还不能用属性标记：自举时先编译 std 的 v0.0.11 不认识新属性，有了属性宏以后未知属性是错误。编译器已认识 `#[signal_entry]`（只许用在 std 的 `extern "C" fn` 上），下一个版本发布、自举改用它以后，std 的处理函数改用这个属性，编译器去掉按路径的判断。）第一版曾让每个 M 预先建一个回调 G 给处理函数用：每个 M 常驻一个 64 KB 的 GC 栈（`stack_shrink` 的上限得放宽），运行时持锁时出错还会卡住，所以改成了 gsignal。自举的第一阶段（v0.0.11 编出的程序）把处理函数当普通的 C 回调，那里出错不一定有报告。各系统的 `sigaction`、`stack_t`、`siginfo`、`ucontext` 布局分别写出（Android 的 bionic 的 `sigaction` 在运行时由 `dlsym` 认出）。Windows 上照 Go 装两个：向量化处理函数（`on_exception`，排在最前）只管 pc 在 navi 代码里的异常，其余的放过去（没有 M 的线程在 C 入口就放过去，不 abort）；未处理异常的过滤器（`on_unhandled`）管 C 代码里没人处理的。只用过滤器不行：出错在 navi 线程的栈上时，Windows 不认识这块栈，沿栈帧找处理函数时停在那里，进程直接结束，过滤器轮不到（CI 上 `fault` 什么也没打印）。向量化处理函数的第一版用的是普通回调入口，太重，嵌套到栈溢出（CI 的第一次尝试）；gsignal 的入口只换 G 寄存器和栈。处理函数在生成的入口切到主 G 的栈之后才装（运行时函数 `main_start`；`sched_init` 时还在系统给的栈上，Windows 上那里调用 navi 函数会被当成主栈溢出，CI 的第一次尝试）。不是 navi 启动的线程（没有 M）上出错时没有报告，直接 abort。测试：`tests/run/fatal.navi` 的 `fault`、`fault_on_thread`。
