# 构建图：一个进程统筹，每个 crate 一个编译子进程（设计）

## 问题

- `navi test a.navi b.navi ...` 给每个路径起一个子进程 `navi test <路径>`，由它自己编依赖、编测试程序、运行。依赖没人统筹：std（或某个目标平台的 std）不在缓存里时，同时跑的几个子进程各编一份。CI 上原生的 std 自举时已进缓存，撞上的是 `tests/run/link_section.navi`：它的几个用例同时编 js-wasm32 的程序，wasm 的 std 被编了三份，这个文件要 18～25 秒。本机清掉缓存后跑 `tools/test.sh`，并行的子进程都各编一份 std。
- `navi build` 在一个进程里做，不会重复编，但缓存里没有的依赖 crate 是按依赖顺序一个接一个编的（`driver::code_split`），互不依赖的也不并行。依赖多的项目第一次编会慢。
- 一个项目的 `navi test`（单元测试、`tests/` 下的每个文件、文档测试）在一个子进程里依次编、依次跑。

## Go 的做法

`go build`、`go test` 都是 go 命令一个进程统筹：

- 先把要做的事排成一张图（action graph）：编每个包、链接每个程序、运行每个测试。同一个包只出现一次。
- 最多同时做 `-p` 件（默认 GOMAXPROCS，即 CPU 数）。一个包编完，依赖它的才开始；互不依赖的并行。
- 每个包的编译是一个 `compile` 子进程，读依赖的导出数据；链接是 `link` 子进程；测试程序也是子进程。
- `compile` 的后端并行度（`-c`）：`-p 1` 时用满 GOMAXPROCS，否则最多 4。
- 两个 go 命令同时跑时互不协调，缓存只保证写入是原子的。

## 设计

### 图

`navi build`、`navi run`、`navi test`、`navi bench` 都先建图再执行：

- **编 crate**：程序依赖的每个 crate（std、path 依赖、git 依赖），按缓存键（`libcache::key`，读 crate 之前就能算出，见 docs/crates.md）去重。缓存里已有的不进图。不同目标平台的同一个 crate 键不同，是不同的节点。
- **编程序**：一个程序（`main` 的二进制、测试程序、文档测试程序、js-wasm32 的库），依赖它用到的各个"编 crate"。
- **运行**（只有 test、bench、run）：依赖它的"编程序"。

建图只需要各个单元的 crate 列表和缓存键（现在的 `units` 和 `split_prepare` 已经算出这些），不用读源码。

### 执行

- 同时做的事最多 `-j N` 件，编 crate、编程序、运行都算。`-j` 的默认值是编译器自己能用的并行数，即 `NAVI_MAXPROCS`（没设时是 CPU 数），同 Go 的 `-p` 默认是 GOMAXPROCS。`navi test` 已有 `-j`（现在的默认值特意不看 `NAVI_MAXPROCS`，见下），`navi build`、`navi run` 加上同一个参数（同 Go 的 `-p` 在 build 和 test 都有）。
- 一个节点的依赖都完成了才开始，就绪的节点按建图的顺序先到先做（输出的顺序和现在一样，按路径的顺序打印）。
- 一个节点失败，依赖它的节点不做，报"依赖失败"；其余的照常做完（同 Go）。

### 子进程

- **编 crate**：新的内部命令 `navi compile-crate <specs>`。specs 文件的格式同 `navi macro-build`（每行一个 crate：名字、fs_root、root、dir、依赖；最后一行是要编的），另加目标平台和影响代码生成的开关。子进程从导出数据读依赖（都已在缓存里），只编这一个 crate，存进缓存（`.lib`、`.navih`），出错时报错退出。和 `macro-build` 一样，用子进程是因为编译器有全局状态（目标平台、`SPLIT_KEYS`、读进来的导出数据等），一个进程同一时间只能编一个。
- **编程序**：`navi build` 只有一个程序时，在统筹的进程里直接编（依赖都已在缓存，和现在热缓存时一样），不多起进程。多个程序时（工作区、`navi test` 的多个路径和测试程序），每个程序一个子进程。
- **运行**：测试程序照现在的样子运行（`--timeout`、输出捕获、超时杀掉）。

### 线程数

两个数，同 Go：

- `NAVI_MAXPROCS` 不是编译器的参数，是每个 navi 程序的运行时都读的环境变量（同 GOMAXPROCS），编译器也是 navi 程序。它只决定 `-j` 的默认值。
- `-j` 是编译器的参数，决定同时做几件事；子进程里的线程数（编译器内部按函数并行）由它推出，照 Go 的 `compile -c`：`-j 1` 时和统筹的进程一样多，否则最多 4。通过子进程的 `NAVI_MAXPROCS` 传下去，不另外看用户设没设。
- 这样 `navi test` 默认值不看 `NAVI_MAXPROCS` 的特例去掉：当初是因为 4 个 CPU 上 `NAVI_MAXPROCS=16` 起了 16 个各 16 线程的进程；有了"子进程最多 4 线程"，是 16 个各 4 线程（同 Go）。
- 测试程序：编译器不替它定线程数。它的运行时照常读 `NAVI_MAXPROCS`（继承自环境），`--test-threads` 原样传给它。

两个都设时不冲突：`-j` 定同时几件（写了就以它为准），`NAVI_MAXPROCS`（记作 P，没设时是 CPU 数）定每个进程最多几个线程，编译子进程是 `-j 1` 时 P、否则 min(4, P)。10 个 CPU 时：

| 设置 | 同时几件 | 编译子进程的线程 | 测试程序的线程 |
|---|---|---|---|
| 都不设 | 10 | 4 | 10 |
| `-j 2` | 2 | 4 | 10 |
| `NAVI_MAXPROCS=2` | 2 | 2 | 2 |
| `NAVI_MAXPROCS=2 -j 8` | 8 | 2 | 2 |
| `NAVI_MAXPROCS=16 -j 1` | 1 | 16 | 16 |

（同 Go：`GOMAXPROCS=2 go build -p 8` 同时 8 个 compile，各 2 个线程。）

### 宏程序

派生宏和属性宏的程序要在展开时才知道要不要编（`resolve::expand` 调 `navi macro-build`），仍由用到它的那次编译去起子进程。它不算在 `-j` 里，同 Go 的 `compile` 自己调的工具。

### 没有缓存时

`NAVI_CACHE=off`（或缓存目录建不起来）时，子进程编出的 crate 没处可放：照现在的做法，在一个进程里依次编。

### 测试里自己编程序的

测试里调 `navi build` 的（如 `link_section` 编 wasm），图管不到（Go 也一样）。`tools/test.sh` 跑 `tests/run` 之前先编一个空的 js-wasm32 库，把 wasm 的 std 编进缓存。

## 不变的

- 产物和现在逐字节相同：crate 的目标文件不管在哪个进程编都一样；stage2 == stage3，任意 `NAVI_MAXPROCS` 下逐字节相同的检查照旧。
- 报错的格式和顺序、`--timeout` 的行为、`navi test` 的输出格式不变。
- `navi lsp` 不用这一套（它不编译）。

## 分步计划

1. **`navi compile-crate` 和建图**：子进程命令；`navi build` 改为先建图，缓存里没有的依赖 crate 由子进程按图并行编，再在本进程编程序；`navi build -j`。测试：一个有两个互不依赖的 path 依赖的项目，冷缓存编出的程序和原来的做法逐字节相同；`-j 1` 和默认的结果相同；依赖出错时报错的格式；`NAVI_CACHE=off` 照旧。自举定点。
2. **`navi test` 用同一张图**：多个路径的依赖统一编一次，再并行编和运行各个测试程序；一个项目的单元测试、`tests/` 下的文件、文档测试各是一个程序，也并行。测试：冷缓存跑 `tests/run`，std 只编一次（数缓存里的 `.lib`）；输出的顺序和现在相同。
3. **`tools/test.sh` 预先编 wasm 的 std；量收益**：冷、热缓存下 `tests/run` 的耗时（本机和 CI），一个有多个依赖的项目冷编译的耗时，记进 docs/bench.md。

## 基线（2026-12-02）

- CI linux-x64：`tests/run` 约 2 分 11 秒（std 已在缓存），`link_section` 18～25 秒。
- 本机（macOS arm64，`navi test tests/run/*.navi`，144 个文件）：冷缓存 80 秒，热缓存 19 秒。冷缓存时第一批同时开跑的文件每个都要 26～29 秒（热缓存时 1～3 秒）：它们各自编了一份 std，最后缓存里仍只有一份（原生的和 wasm 的各一个 `.lib`），其余的白编了。
