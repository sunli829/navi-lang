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
- 导出数据：读进来的 crate 不需要再读这些文件（内容在目标文件的数据里）；泛型函数体里的调用在下游实例化时要内容，所以导出数据里记下每个调用处的内容（或者限制：泛型函数里不能用，先这样做）。

## 7. 基准的内存统计（Go 的 -benchmem）

- `navi bench` 每个基准多报两项：每次迭代分配的字节数和次数：`bench 名字   1234 ns/iter   56 B/iter   2 allocs/iter (N iterations)`。默认就报（Go 要 `-benchmem`，这里开销很小）。
- 运行时加计数：每个 P 记下分配的次数和字节数（在分配的快路径上加两个非原子的计数，同 Go 的 mcache 统计），`std::gc::stats()` 加 `total_allocs`、`total_allocated_bytes`（同 Go 的 `Mallocs`、`TotalAlloc`），读时把各 P 的加起来。
- `Bencher::iter` 在计时前后各读一次，差值除以迭代次数。

## 分步计划

1. 基准的内存统计（最小，先做）。测试：一个每次迭代分配一个 `Vec` 的基准报出非零的 B/iter 和 allocs/iter，不分配的报 0。（2026-12-02 完成：计数在 `gc::alloc0`，多线程时记在当前 M 上（`sched::count_alloc`，同 Go 的 mcache 统计），只有一个线程时记在全局；`gc::alloc_totals` 加起来，字节数是请求的大小。`tests/harness` 的 `bench_alloc`：128 B/iter、1 allocs/iter；分配的快路径没有可见的变慢（每次 25～26 ns，同原来）。）
2. `include_str` / `include_bytes`。测试：内容正确；改了被包含的文件，程序重编（缓存键变）；路径错误、非 UTF-8 的报错位置。
3. 多个目标（lib + main、`src/bin`）和 `--bin`。测试：`tools/test.sh` 的 projects 加一个有库、两个程序、`tests/` 的包；`navi run --bin`；`NAVI_BIN_EXE_*`；文档测试。
4. `[dev-dependencies]`。测试：开发依赖只在测试里可用，普通构建不拉取；开发依赖反过来依赖本包。
5. `default-members`、`[workspace.package]` 继承。测试：根目录的 `navi build` 只编默认成员；`std::build::package_version()` 拿到继承的值。
6. 工作区的程序同时编。测试：两个程序的工作区，结果和一个接一个编逐字节相同；报错按成员顺序。
7. 构建脚本（只生成代码）。测试：生成一个 `.navi` 模块并使用，生成一个数据文件用 `include_str` 读；包里文件不变时不重跑，变了重跑；`rerun-if-changed` 只看声明的文件，`rerun-if-env-changed` 的变量变了重跑；`warning` 打印；用了 `[build-dependencies]`；失败时的报错。
