# 包的补全：多个目标、开发依赖、工作区、构建脚本、内嵌文件、基准的内存统计（设计）

用户在 2026-12-02 定下的七项，都照 Cargo（构建脚本和内嵌文件另参照 Go 的 `//go:embed`），在 v0.0.12 之后做。每一项能单独验证和提交。

## 现状

- 一个包（`navi.toml` 的 `[package]`）就是一个 crate：有 `src/main.navi` 就是程序，否则 `src/lib.navi` 是库（`project::member`）。程序和库不能同在一个包里。
- 依赖只有 `[dependencies]`；`[workspace]` 有 `members`（可用模式）、`exclude`、`[workspace.dependencies]` 和成员里的 `{ workspace = true }`。
- 工作区里的程序一个接一个编（`driver::build_command` 按单元循环）；共用的依赖已经只编一次（docs/build-graph.md）。
- `navi bench` 只报 ns/iter。

## 1. 一个包里的库和多个程序（Cargo 的 targets）

- 一个包可以同时有：库 `src/lib.navi`（至多一个），程序 `src/main.navi`（名字是包名）、`src/bin/名字.navi`、`src/bin/名字/main.navi`（名字是文件或目录名）。同 Cargo 的自动发现；暂不支持在 `navi.toml` 里写 `[[bin]]`、`[lib]` 改路径和名字。
- 包里有库时，它的每个程序都依赖这个库（用包名，`-` 换成 `_`），同 Cargo。程序之间不能互相依赖。
- 别的包依赖这个包时，用的是它的库；只有程序的包不能被依赖（现在就是这样报错）。
- `navi build`：编库和所有程序，程序放 `target/名字`。`navi run`：包里只有一个程序时运行它，多个时要写 `--bin 名字`（同 Cargo）。`navi build --bin 名字` 只编那一个。
- `navi test`：库的单元测试、每个程序的单元测试、`tests/` 下的每个文件（依赖库）、库的文档测试，各是一个测试程序（同时编和运行，docs/build-graph.md）。`NAVI_BIN_EXE_名字` 对每个程序都设置。
- 内部：`project::Member` 改成"包"，带一个可选的库目标和一组程序目标；`driver::Unit` 改为对应一个目标。`-p` 仍然选包。

## 2. `[dev-dependencies]`

- 写法同 `[dependencies]`（含 `{ workspace = true }`）。
- 只在编测试程序时加进来：库和程序的单元测试（`cfg(test)` 的那个 crate）、`tests/` 下的文件、文档测试、`navi bench`。普通的 `navi build` / `run` 不读它们，也不拉取它们的 git 仓库。
- 开发依赖可以依赖本包（同 Cargo：测试工具包反过来依赖被测包），不会成环，因为本包被编两次：一次是普通的库（给开发依赖用），一次是带 `cfg(test)` 的测试程序。
- `navi.lock` 也锁开发依赖的 git 提交。

## 3. 工作区的程序同时编

- `navi build` 在工作区根目录（或选了多个包）时：先用构建图把所有成员共同依赖的 crate 编一次（`graph::plan` / `run`，同 `navi test` 的 `prepare_tests`），再给每个要编的程序开一个子进程（`navi build -p 包 --bin 名字`，隐藏的单目标模式），最多同时 `-j` 个；报错和警告按成员顺序打印（复用 `test_children` 的有序输出）。
- 只有一个目标时照旧在本进程编。

## 4. `default-members` 和 `[workspace.package]` 的继承

- `[workspace] default-members = [...]`：在根目录不带 `-p` 执行 `build` / `test` / `run` 时只作用于它们（同 Cargo）；没写时是全部成员。
- `[workspace.package]` 可以写 `version`、`authors`、`description`、`license`、`repository`、`homepage`；成员里写 `version.workspace = true`（TOML 带点的键，解析器已支持）就取工作区的值。`std::build::package_version()` 等拿到的是继承后的值，缓存键也用它。
- `name` 不能继承（同 Cargo）。

## 5. 构建脚本（Cargo 的 build.rs）

- 以生成代码为主（用户 2026-12-02 定）：不像 Cargo 的 build.rs 那样还能指定链接库、设 cfg、设变量、编 C 代码。链接库：navi 只链接动态库（`#[link]`，运行时由系统的动态加载器找），没有静态库和搜索路径，用处不大；设变量可以用生成常量代替；设 cfg 主要用于按构建环境（如装的 C 库版本）切换手写代码，场景少，先不做。
- 包根目录的 `build.navi` 是构建脚本：编这个包之前，先把它编成宿主平台的程序运行（复用派生宏程序的编法：`navi macro-build` 那套子进程和缓存）。它可以有自己的依赖：`[build-dependencies]`（同 Cargo），默认只有 std。
- 运行时的环境变量（同 Cargo 的命名，前缀换成 NAVI）：`NAVI_OUT_DIR`（这个包、这次构建配置专用的输出目录，在缓存目录下）、`NAVI_MANIFEST_DIR`（包的目录）、`NAVI_TARGET`（os-arch，生成的代码可能因平台而不同）、`NAVI_PKG_NAME`、`NAVI_PKG_VERSION`。
- 它在标准输出里写的指令（同 Cargo 的 `cargo:` 行，前缀换成 `navi:`），只有三条：
  - `navi:rerun-if-changed=路径`：这些文件（或目录，同 Cargo）变了才重跑；写了它，就不再是"包里任何文件变了都重跑"；
  - `navi:rerun-if-env-changed=变量`：这个环境变量变了也重跑（脚本读环境变量时必须写，否则缓存会给出旧结果）；
  - `navi:warning=文字`：作为警告打印。
  其余输出只在失败时显示。
- 生成的代码：脚本把 `.navi` 文件写进 `NAVI_OUT_DIR`，包里用 `#[path = "$OUT_DIR/名字.navi"] mod 名字;` 引入（`#[path]` 里只认这一个变量，没有宏）。也可以写数据文件，用下面的 `include_str` / `include_bytes` 读（路径同样可以以 `$OUT_DIR/` 开头）。
- 缓存：脚本的输出（`NAVI_OUT_DIR` 里的文件和警告）按"脚本和它依赖的缓存键、目标平台、`rerun-if-changed` 的文件内容（没写时是包里除 `target/` 外所有文件的内容，同 Cargo）、`rerun-if-env-changed` 的变量值"缓存；这个包的缓存键加上输出的哈希。脚本读了别的输入而没有声明，缓存就可能给出旧的结果（同 Cargo）。
- 失败时（退出码非 0）报错，带上它的标准输出和标准错误。

## 6. `include_str` / `include_bytes`

- navi 没有宏，做成编译器认识的 std 函数：std 里声明 `#[intrinsic] pub fn include_str(path: &str) -> &str;`、`#[intrinsic] pub fn include_bytes(path: &str) -> &[u8];`，放进 prelude。编译器认的是这两个定义（`#[intrinsic]` 只许在 std 里用，同现有的内建函数），不是名字：用户自己的同名函数、遮住它的局部名字照常是用户的；`use std::include_str as inc;` 改名后照样能用。名字解析和类型检查把它当普通调用（签名来自声明），只多两处：类型检查要求参数是字符串字面量，生成 MIR 时把调用换成文件内容的常量。路径相对于调用所在的文件（同 Rust），可以以 `$OUT_DIR/` 开头（构建脚本的输出）。
- 编译时把文件内容读进来，成为只读数据（同字符串字面量）；文件不存在、不是 UTF-8（`include_str`）在调用处报错。
- 缓存键：算 crate 的键时（读 crate 之前，`libcache::key`）文本扫描源文件里的 `include_str(` / `include_bytes(` 加字面量（同现在扫描 `build` 的做法；只有这一步按名字，扫多了只是多算一个文件的哈希），把这些文件的内容哈希加进键；扫描不到的写法（参数不是字面量）类型检查时本来就报错。参照 Go：`//go:embed` 的文件在算 action ID 之前由 go list 收集。
- 导出数据：读进来的 crate 不需要再读这些文件（内容在目标文件的数据里）。泛型函数体里的调用在下游实例化时要内容：导出数据存的是语法树，下游重新做类型检查和生成 MIR，这时按导出数据里的文件路径（crate 现在所在的目录）再读一次。这个 crate 的缓存键要读它的全部源文件才算得出，所以它能用时文件就在；它的键带着文件的哈希，下游的键带着它的键，文件改了两边都重编（原先打算记下内容或禁止在泛型函数里用，都不需要）。

## 7. 基准的内存统计（Go 的 -benchmem）

- `navi bench` 每个基准多报两项：每次迭代分配的字节数和次数：`bench 名字   1234 ns/iter   56 B/iter   2 allocs/iter (N iterations)`。默认就报（Go 要 `-benchmem`，这里开销很小）。
- 运行时加计数：每个 P 记下分配的次数和字节数（在分配的快路径上加两个非原子的计数，同 Go 的 mcache 统计），`std::gc::stats()` 加 `total_allocs`、`total_allocated_bytes`（同 Go 的 `Mallocs`、`TotalAlloc`），读时把各 P 的加起来。
- `Bencher::iter` 在计时前后各读一次，差值除以迭代次数。

## 分步计划

1. 基准的内存统计（最小，先做）。测试：一个每次迭代分配一个 `Vec` 的基准报出非零的 B/iter 和 allocs/iter，不分配的报 0。（2026-12-02 完成：计数在 `gc::alloc0`，多线程时记在当前 M 上（`sched::count_alloc`，同 Go 的 mcache 统计），只有一个线程时记在全局；`gc::alloc_totals` 加起来，字节数是请求的大小。`tests/harness` 的 `bench_alloc`：128 B/iter、1 allocs/iter；分配的快路径没有可见的变慢（每次 25～26 ns，同原来）。）
2. `include_str` / `include_bytes`。测试：内容正确；改了被包含的文件，程序重编（缓存键变）；路径错误、非 UTF-8 的报错位置。（2026-12-07 完成，做法如下。）
   - std 的根模块声明 `#[intrinsic] pub fn include_str(path: &str) -> &str;`、`include_bytes(path: &str) -> &[u8];`，放进 prelude；编译器按定义认（`crate::include::kind`：std 里带 `#[intrinsic]` 的这两个），用户的同名函数照常是用户的。
   - 类型检查（`check_include`）：参数必须是字符串字面量；读文件（`include::read`，路径相对于调用所在的文件，绝对路径照用），读不到、`include_str` 读到的不是 UTF-8 时在参数处报错。泛型函数和 trait 的默认方法里也能用：下游从导出数据重新检查函数体时再读一次（见第 6 节）。
   - MIR：调用换成 `C_STR` / `C_BYTES` 常量，和字面量一样进只读数据。
   - 缓存：`libcache::key` 用 `include::scan` 扫描每个源文件里 `include_str(` / `include_bytes(` 后面的字面量，把文件内容的哈希（不存在时记 missing）加进键；读到的文件记进程序缓存的清单（`cache::READ` 改成存字节，`note_bytes`）。
   - `$OUT_DIR/` 开头的路径等第 7 步（构建脚本）再做。
   - 测试：`tests/run/include.navi`（文本、字节、`..` 路径、用户的同名函数、泛型函数、trait 默认方法）；`tests/types/err/include.navi`（非字面量、文件不存在、非 UTF-8）；`tools/test.sh` 的 projects 用 `tests/packages/incl`（库和程序各包含一个文件，库的泛型函数也包含，程序经导出数据编译它），改了哪个文件，下次运行就看到新内容。
3. 多个目标（lib + main、`src/bin`）和 `--bin`。测试：`tools/test.sh` 的 projects 加一个有库、两个程序、`tests/` 的包；`navi run --bin`；`NAVI_BIN_EXE_*`；文档测试。
4. `[dev-dependencies]`。测试：开发依赖只在测试里可用，普通构建不拉取；开发依赖反过来依赖本包。（2026-12-05 完成，做法如下。）
   - `manifest` 读 `[dev-dependencies]`；`deps::load_project` 只在 `dev` 时（`navi test` / `bench`、`navi update`）加载每个成员的开发依赖（`Loaded::dev_deps`）。普通构建不读也不拉取；写 `navi.lock` 时保留已有的条目，测试锁下的开发依赖不会被构建删掉。
   - 单元测试的 crate 集合由 `Loaded::test_program` 给出：被测的 crate 加上开发依赖。开发依赖反过来依赖本包时，被测的那份另起名 `名字__test`（显示名不变，`std::build` 的包信息照抄）。
   - `tests/` 下的文件和文档测试用 `Unit::tests_specs` / `tests_deps`：库（没有库时是包的依赖）加上开发依赖。
   - `#[test]`、`#[bench]` 的条目照 Rust（和 spec 1.15）隐含 `cfg(test)`。原来普通构建也编它们，单元测试就用不了开发依赖。
   - 测试：`tests/packages/check`（kit 的开发依赖，反过来依赖 kit，kit 的单元测试、`tests/cli.navi`、文档测试都用它）；`user` 的开发依赖是一个不存在的 git 仓库，构建、运行都不碰它；程序里用开发依赖报错；`tools/test.sh` 的 git 开发依赖：构建不锁，测试锁，之后的构建保留。
5. `default-members`、`[workspace.package]` 继承。测试：根目录的 `navi build` 只编默认成员；`std::build::package_version()` 拿到继承的值。（2026-12-05 完成，做法如下。）
   - `manifest` 把包信息收进 `PackageInfo`，`[package]` 里写成 `KEY.workspace = true` 的键记进 `inherits`。`[workspace]` 读 `default-members` 和 `[workspace.package]`（只许 version、description、authors、license、repository、homepage）。
   - `project::member` 解析继承，得到 `Member::info`：工作区就是自己（根目录的包），或者 `workspace_of` 找到的那个；工作区没给的键报错。`driver::note_package` 从 `Member` 取，`std::build` 和缓存键都用继承后的值。
   - 根目录不带 `-p` 时只选 `default-members`（写法同 `members`，必须是成员）；`-p` 照旧可以选任何成员。
   - 测试：`tests/packages/wsinherit`（app 继承版本和作者，是唯一的默认成员；extra 有自己的版本）；工作区没给的键报错；manifest 的单元测试。
6. 工作区的程序同时编。测试：两个程序的工作区，结果和一个接一个编逐字节相同；报错按成员顺序。（2026-12-05 完成，做法如下。）
   - 要编的目标多于一个（工作区的成员、一个包的库和程序），并且 `-j` 大于 1 时，`navi build` 先用构建图把它们的程序要的 crate 各编一次（`build_parallel`：`graph::plan`、`run`），再给每个目标开一个子进程（隐藏的 `navi build 路径 --part K`，带上 `-s`、`-c`、`-a`、`-p`、`--bin`、`--target`、`--linker`、`--var`），最多同时 `-j` 个，按目标顺序打印各自的输出（`run_children`，原来 `navi test` 的 `test_children` 推广成可以跑 `build`）。只有一个目标时照旧在本进程编。
   - 量：kit（一个库、三个程序），冷缓存下 2.52 s（`-j 1`）对 2.17 s。大头是它们共用的 std，先编一次；程序之间并行。
   - 测试：`tools/test.sh` 的 projects，kit 一个接一个编（`-a -j 1`）和同时编（`-a`），三个程序逐字节相同；两个程序都有错时，报错各一行、按顺序。
7. 构建脚本（只生成代码）。测试：生成一个 `.navi` 模块并使用，生成一个数据文件用 `include_str` 读；包里文件不变时不重跑，变了重跑；`rerun-if-changed` 只看声明的文件，`rerun-if-env-changed` 的变量变了重跑；`warning` 打印；用了 `[build-dependencies]`；失败时的报错。（2026-12-07 完成，做法如下。）
   - `manifest` 读 `[build-dependencies]`；`project::Member::build`：包目录里有 `build.navi`（有构建依赖却没有脚本是错误）。`deps::load_project` 记下加载到的每个带脚本的包（成员和依赖包，同 Cargo），最后加载各自的构建依赖（`Graph::deps_list` 的第三种表），放进 `Loaded::scripts`。
   - `load_project` 的最后运行它们（`crate::buildscript::run_all`），所以 build、run、test、doc 都在读任何 crate 之前；离线加载（语言服务器）不运行，只用上次的输出（`use_existing`）；`navi update` 不运行。
   - 运行一个脚本：先运行它的程序用到的包的脚本；用 `navi macro-build` 把 std、构建依赖和 `build.navi`（crate 名 `包名__build`）编成宿主平台的程序（派生宏程序的那套，带程序缓存）；工作目录是包目录，设 `NAVI_OUT_DIR`、`NAVI_MANIFEST_DIR`、`NAVI_TARGET`、`NAVI_PKG_NAME`、`NAVI_PKG_VERSION`。输出目录在缓存目录的 `build/<包目录和目标的哈希>/out`（没有缓存时在临时目录），同一个包、同一个目标总是同一个目录，不清空（同 Cargo）。
   - 是否重跑：同目录下的 `state` 记着程序的哈希、目标、声明的 `rerun-if-changed`（没有时是包里除 `target/` 和点开头的文件外的全部文件）和 `rerun-if-env-changed`、这些输入的哈希、输出目录的哈希；都没变就不运行。`navi:warning` 只在运行时打印（同 Cargo），不认识的 `navi:` 指令是错误。失败时报错带上它的标准输出和标准错误。
   - 包的各个 crate 的缓存键加上输出目录的哈希（`buildscript::key_line`），并把输出目录里的文件记进程序缓存的清单：库常在另一个进程里编，那里读到的文件主进程看不到，不记的话程序缓存会给出旧的可执行文件。
   - 子进程（compile-crate、`build --part`、`macro-build`、测试的子进程）从环境变量 `NAVI_OUT_DIRS` 拿到各包的输出目录和哈希，不再运行脚本；运行脚本时把它去掉。
   - `#[path]`（同 Rust，`resolve::load` 的 `mod_path_attr`）：写在文件顶层时相对于文件所在的目录，写在内联模块里时相对于那个模块的目录（`Module::path_dir`），绝对路径照用（`in_crate`）；`#[path]` 指向的文件当作 mod.navi，它声明的模块在它旁边。`$OUT_DIR/` 开头是输出目录里的文件；`include_str("$OUT_DIR/...")` 同样展开（`include::path_of`）。没有构建脚本时用 `$OUT_DIR` 报错。crate 的缓存键用 `resolve::load::module_paths` 扫描源文件里的 `#[path]`（按同样的规则，跟踪内联模块），把 `src/` 以外的文件（和它们声明的模块文件）的哈希加进键。
   - 测试：`tools/test.sh` 的 projects 用 `tests/packages/gen`（构建依赖 `tests/packages/genhelp`）：库用生成的模块，程序用 `include_str` 读生成的文件；改了无关文件不重跑；改了 `input.txt`、`GEN_EXTRA` 重跑；`GEN_FAIL` 时报错带输出；`navi test`。`tests/resolve/err/paths.navi`：`#[path]` 的文件不存在、没有构建脚本。`tests/run/path_attr.navi`：顶层、内联模块里的 `#[path]`，`#[path]` 文件旁边的子模块。`tests/packages/pathmod`：库的模块在 `src/` 外，改了它和它声明的模块都重编。

## 第 3 步的实现要点（2026-12-05）

现在"一个包就是一个 crate"，而一个程序里 crate 的名字就是它的身份：名字解析（`resolve` 的 `crates` 表）、`cfg(test)`（`test_crate`）、符号（`symbols::def_id` 以 crate 名开头）、`find_main`、`PACKAGES`、导出数据的预读都按名字找。库和主程序都叫包名会互相覆盖：程序的 `mod util;` 和库的是同一个文件，符号也会相同。所以：

- **程序 crate 有自己的内部名字**：包没有库时，主程序沿用包名；否则是 `包名__bin__程序名`（`project::Bin::krate`）。这个名字在依赖图里保留，别的 crate 不能用。
  - 显示名放在 `CrateSpec::display`、`Crate::display` 里，是程序名，随 spec 传给编译 crate 的子进程。`Module::path()`（日志的 target、诊断里的类型名）用显示名，所以程序 `app` 的日志 target 仍是 `app::net`。
  - 程序里写 `包名::x` 指库（依赖），`crate::x` 指程序自己。
- **`project::Member` 是包**：
  - `lib`：库的根文件，没有时为空；
  - `bins`：(程序名, 根文件)，主程序在前，其余按名字排序。
  - 发现规则：`src/lib.navi`；`src/main.navi`（名字是包名）；`src/bin/名字.navi`、`src/bin/名字/main.navi`。程序名要合法、不能重复。
- **`deps`**：
  - 每个包给出库的 spec（若有）和每个程序的 spec。程序的依赖是包的依赖，加上 `包名=库`。
  - `Loaded` 按 (包目录, 目标) 找 crate；`program(l, m, 目标)`。
  - 别的包依赖这个包时只用它的库；没有库就报错，同现在。
- **`driver::Unit` 对应一个目标**：
  - `target`：输出名，`target/程序名`，`NAVI_BIN_EXE_程序名`；
  - `name`：crate 名；
  - `root`：包目录加根文件，作程序缓存的键。
  - `units(路径, -p, --bin)`：库在前，然后各程序。`navi build --bin 名字`、`navi run --bin 名字`；`run` 遇到多个程序而没给 `--bin` 时报错并列出名字。
- **`navi test` 按包**：
  - 先跑各目标的单元测试（库、各程序）；
  - 再编好所有程序，设好每个程序的 `NAVI_BIN_EXE_*`；
  - 然后跑 `tests/` 下的文件，有库时它们依赖库；
  - 最后跑库的文档测试，只收集库的模块树里的文件，不含 `src/main.navi` 和 `src/bin/`。
  - `--part` 的编号随之改，`test_parts` 和 `test_path` 保持一致。
- **缓存键**：库和程序的 crate 名不同，键本来就不同。包里的 crate（根文件在 `src/` 下）的键只算 `src/` 下的文件，不含 `tests/`、`target/`；库再除去 `src/main.navi` 和 `src/bin/`，改一个程序不会让库重编（`libcache::key` 带上根文件）。
- **其他用到的地方**：
  - `navi doc`：有库时只文档化库；
  - `navi fmt`：`src/bin/` 下的根文件也是根；
  - LSP：有库时分析库，否则分析主程序；程序自己的文件仍按单文件分析，以后再按目标分析；
  - js-wasm32：有库时只编库，跳过程序。

