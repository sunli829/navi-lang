# 常量初值直接放进数据段（设计）

现在每个 static 和每个不是已知整数的自由常量，初值都由一个初始化函数在启动时算出来写进去（`mir::build` 的 `static_init`，`rtgen::gen_main` 按依赖顺序逐个调用）。数据段里只有零。常量表因此变成大段代码：编译器里 310 个初始化函数共 205 KB 机器码（`__text` 的 2%），最大的是 `unicode::CATEGORIES`（6600 个 u32，数据 26 KB，代码 83 KB）、`rt::pow10::POW10_TAB`（27 KB）、`unicode::TO_LOWER`（25 KB）。`&str` 表（`http::hpack` 的 `STATIC`）还要逐个元素带写屏障地写（docs/statics.md）。

## Go 的做法

- `staticinit`（cmd/compile/internal/staticinit）：包级变量的初始化语句，能在编译期算出的直接变成数据：常量、字符串（指向只读数据的指针加长度）、全局变量或函数的地址、由这些组成的复合字面量，切片字面量的底层数组也静态分配；从另一个不会再被赋值的全局变量复制（`staticcopy`）；内联之后的调用也算（Go 1.20 起）。
- 算不出来的才留在包的 init 函数里，照原来的顺序运行。
- 结果是数据加重定位，链接器按地址填上；没有代码。

Rust 走得更远：`const` 和 `static` 的初值必须能在编译期求出，`const fn` 在编译期解释执行（Miri 的核心）。

## navi 的情况

- 计划（docs/plan.md 第 3 节、spec 的 `const fn`）本来就写着"const 求值：MIR 解释器，有步数上限"，但只做了整数（`types::consteval`：字面量、运算、类型转换、引用别的常量）。`const fn` 只是一个标记。
- 带重定位的常量数据已经有现成的：Location、vtable、类型描述符都在 DATA_CONST 里用 `reloc(ABS64, sym)` 指向字符串等符号，merge 会随原子搬动重定位，wasm 的链接器也处理数据段里的 ABS64。
- 静态区按类型的位图扫描（docs/statics.md）：位图只看类型，和初值无关。初值里的指针只会指向只读数据、DATA_CONST、DATA 或代码，都不是堆对象，收集器碰到也无害。

## 设计

1. **求值：MIR 解释器**（同 Rust 的编译期求值；Go 只认字面量和内联后的调用，这里的解释器覆盖它们，也覆盖 `const fn` 调用和循环，符合 spec 里 `const fn` 的意思）。
   - 对每个初始化函数，在 MIR 优化（内联、copyprop、sroa）之后解释执行一遍。内存是字节加"符号指针"：局部变量和 static 各有一块缓冲区，按后端同一套类型布局（字段偏移、枚举的标签和空指针优化）读写；指针值是（符号，偏移），符号可以是字符串、字节串、函数、vtable、别的 static。
   - 支持：整数、浮点（IEEE，同目标机）、布尔、字符运算和转换，聚合、枚举的构造和读取，数组和 `[x; N]`，分支和循环，调用有 MIR 函数体的函数（同一 crate 的，或导出数据里带着的模板），读常量和"不会再被改的" static（非 `mut`、类型里没有原子类型和原始指针，同 Go 的 `staticcopy`）。
   - 求不出就退回原来的初始化代码，行为不变：分配（堆）、C 调用、有副作用的内建函数、指针转整数后的运算、读 `static mut` 或会被改的 static、溢出等会 panic 的情况（照旧在运行时 panic）、超过步数上限（暂定一百万步）。
2. **生成**：求出来的 static 在 DATA 里的原子就是这些字节，指针处加 ABS64 重定位；不生成初始化函数，`gen_main` 和 crate 的初始化里不再调用它。没求出来的照旧。顺序不受影响：数据段在任何代码运行之前就是好的，代码初始化的 static 读它们也对（运行时的早期 static 同样）。
3. **一致性**：
   - 位图照旧按类型生成。
   - 初值不经写屏障：程序开始时还没有收集，初值也不指向堆。
   - 分开编译的 crate 各自生成同一个常量时字节相同，merge 留第一个，同现在。
   - wasm 的数据段同样处理。
4. **诊断**：`-d nostaticdata` 全部退回初始化代码（出问题时对照、二分）；`-d staticdata=名字` 打印名字含它的 static 求值的结果，或在哪一步、为什么没求出来。

不在这次范围（以后另做）：
- 只读的常量放进 DATA_CONST，不扫描；
- 关联常量现在每次使用都调用一次求值函数，以后可以各自变成一个数据符号；
- `const` 要求必须能在编译期求出（Rust 的规则），这要改 spec。

## 校验

- 测试 tests/run/static_data.navi：
  - 数字表、`&str` 表、嵌套的结构体和枚举（含 `Option<&T>` 的空指针优化）；
  - 函数指针、`&dyn` 引用、指向别的 static 的引用；
  - `const fn` 调用（`Mutex::new`、`LazyLock::new(f)`）和循环算出的表；
  - 会溢出的初值照旧在运行时 panic；
  - `-d nostaticdata` 下结果相同。
- 自编译循环 stage2 == stage3，tests/run、wasm、运行时模式和压力组合照旧。
- 量：编译器体积（预计少一百多 KB：代码少 205 KB 中的大部分，数据多几十 KB）、启动时间（hello 的运行时间）、编 std 加 hello 的时间（解释器的开销）。

## 分步

1. 解释器、生成、两个诊断开关；编译器自己的 static 先全部过一遍，看哪些没求出来、为什么。
2. 补上第 1 步发现缺的支持，测试、量、文档（docs/statics.md、runtime.md、spec 的 `const fn`）。

## 做法（2026-12-04）

- `crate::staticdata`：Plan 收尾、static 按依赖排好序之后（`codegen::finish_plan`），逐个解释执行每个 static 的初始化实例（`Inst`，MIR 优化之后的函数体，类型按实例代入）。内存是字节加"符号指针"（分配、函数、vtable），布局用 `layout::Computer`，和后端同一套；函数值、vtable 经实例的调用点表（`site_target`、`site_vtable`）找到。纯计算的内建函数（`size_of`、`wrapping_*`、`mul_hi`、切片和字符串的指针与长度、`ptr_offset`）照算，其余的、C 调用、分配、`defer`、`#[track_caller]`（会 panic 的）、闭包、虚调用、整数溢出、除以零、越界、移位超过位宽、浮点转整数越界或 NaN、128 位运算都退回初始化代码。读别的 static 只限常量和非 `mut`、类型里没有原子类型的（它们已经先算好）。
- 结果 `Plan::static_data`：`objdata` 把字节写进 static 在 DATA 里的位置，指针字加 ABS64 重定位（static、字符串、函数的代码或 C 入口、vtable）；`rtgen` 的入口和分开编译的 crate 的初始化函数不再调用它的初始化。重定位不带偏移，指向值内部的指针（`&TABLE[3]`）退回代码。
- 诊断：`-d nostaticdata`、`-d staticdata=名字`。
- 编译器自己的 810 个 static 和常量里 771 个成为数据；其余 39 个：37 个分配（`Vec::new()`、`Mutex::new()`、`HashMap` 等，句柄指向堆）、2 个 128 位常量。程序里的同样（hello 的 372 个里 353 个）。
- 量：编译器 17.98 MB → 17.60 MB（`__text` 少 172 KB，DATA_CONST 少 90 KB，初始化函数及只有它们调用的代码都去掉了）；hello 691 KB → 585 KB；编 std 加 hello 1.93 s → 1.89 s（各 8 次：要生成的代码少了，解释执行的时间可以忽略）；hello 的启动时间在误差内。
- 测试 tests/run/static_data.navi：数字表、`&str` 表、字节串、浮点、`static mut`、枚举（带字段、空指针优化的 `Option<&T>`）、指向别的 static 的引用、函数指针（C 函数指针在 js-wasm32 以外）、`&dyn`、`const fn` 里的循环和调用、移位和类型转换、读另一个 static。
- 以后可以做：分配的对象也放进数据段（Go 对切片字面量的底层数组就是这样，放在 DATA 里按位图扫描），剩下的 37 个大多能变成数据。

## 修正（2026-12-04，97f3709 之后）

- 判断一次读写碰到哪些指针字时从前一个字开始算：在偏移 8 处写一个字段会删掉偏移 0 处的指针，结果里那个指针成了空指针（`tests/run/static_data.navi` 的 `a_field_written_after_a_pointer`，修前失败）。
- 给 static 排初始化顺序时（`codegen::order_statics`），代码读到的别的 crate（单独编译的）的 static 也被加进了这一部分的 static，于是这里也定义了一份（全是零），合并时同名的留第一个部分的：以前每份都由它那个 crate 的初始化函数按名字写入，碰巧没事；它的值成为数据之后，留下的可能是这份零（`tests/derive/app` 里宏 crate 的注册表 `PLUGINS` 是零，注册时崩溃；CI 上 97f3709 的自举在几个平台上卡住，很可能也是 std 的 static 在编译器里成了零）。现在只排这一部分自己的 static，别的 crate 的只当作依赖。
