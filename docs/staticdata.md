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

## 第二部分：初值里分配的对象也放进数据段（设计，2026-12-04）

剩下的 37 个（编译器里）都因为分配退回代码：`Vec::new()` 分配一个 `RawVec` 头，`Mutex::new()` 分配 `MutexState`，`HashMap::new()`、`String::new()` 同理。Go 对包级变量里的复合字面量也是这样：切片字面量的底层数组、`&T{...}` 的对象，编译期就放进数据段（`staticinit` 的 `staticname`），不在堆上分配。

- **求值**：`Stmt::Box`（逃逸的局部变量的堆单元）和 `alloc_array::<T>(n)`（Vec 的缓冲区）在解释器里是一块新的内存，记下它的类型（数组时是元素类型和个数）。只在创建它的 static 求值期间可读写；之后只当地址（别的 static 的初始化读不到它的内容：它在运行时可能被改，同"会变的 static"）。原始字节的分配（`alloc(size, noscan)`，不知道哪些字是指针）照旧退回代码。
- **生成**：static 的值里指到的每个这样的对象，成为 DATA 里的一个原子（符号 `<static 的符号>.a<k>`，按第一次被指到的顺序编号，确定的），字节和指针重定位同 static 本身；位图按它的类型布局记下指针字（数组按元素重复）。没有被 static 的值指到的（求值中途的临时对象）不生成。
- **运行时**：这些对象不在堆里，收集器不回收（同 static：`span_of` 找不到的地址算作活的），按位图在每轮开始扫描一次；程序之后写进去的指针都有写屏障（同 static），所以 `Vec::push` 换缓冲区、`Mutex` 改状态都照常。弱引用、cleanup 用在这样的对象上，同用在 static 上（永远活着）。和 Go 一样，被 static 放弃的对象也不回收（几十字节，只在初始化时创建一次）。
- **128 位**：两个 128 位常量（`UNIX_EPOCH`）顺便支持：解释器的整数运算按 16 字节做（编译器自己就能用 `i128`）。
- **校验**：
  - tests/run/static_data.navi 加上：static 的 `Vec`、`String`、`HashMap`、`Mutex` 初值正确，之后 `push`、插入、加锁在收集压力下（gcminheap、clobberdead、gcverify）正常；两个 static 指到同一个对象。
  - 量：剩下多少个退回代码、编译器体积、启动时间。
- **分步**：一步做完（解释器、生成、位图、测试、文档）。

### 做法（2026-12-04）

- 解释器：`Stmt::Box` 和 `alloc_array::<T>(n)` 是一块新内存（记下类型和个数），只在创建它的 static 求值期间可读写。static 求出之后，它的值（和这些对象）指到的对象按顺序编号，成为它的第 k 个对象；别的 static 只能复制指向它们的地址（读到同一个对象）。
- 生成：`objdata` 在 static 之后接着放它的对象（符号 `<static 的符号>.a<k>`），字节和重定位同 static；位图按对象的类型（数组按个数重复）记下指针字，收集器每轮开始时扫描它们，之后的写入有写屏障。
- 128 位常量照后端的读法（`bytes` 是高位字）；128 位运算仍退回代码。
- 编译器的 814 个 static 和常量里 811 个是数据，剩下 3 个：一个读当前时间（`START`）、两个调用了别的 crate 里非泛型函数（它的函数体不在这个 crate 的导出数据里：`String::from`、`Mutex::new`）。编译器 17.58 MB（第一部分之后 17.60 MB）。
- 测试：static 的 `Vec`、`String`、`HashMap`、`Mutex`、`&T` 初值正确，之后在收集压力下 `push`、插入、加锁正常；两个 static 指到同一个对象。
- 以后可以做：导出数据带上小的非泛型函数的函数体（内联也用得上），用户 crate 里 `Mutex::new()` 这类也能算出。

## 修正（2026-12-04，97f3709 之后）

- 判断一次读写碰到哪些指针字时从前一个字开始算：在偏移 8 处写一个字段会删掉偏移 0 处的指针，结果里那个指针成了空指针（`tests/run/static_data.navi` 的 `a_field_written_after_a_pointer`，修前失败）。
- 给 static 排初始化顺序时（`codegen::order_statics`），代码读到的别的 crate（单独编译的）的 static 也被加进了这一部分的 static，于是这里也定义了一份（全是零），合并时同名的留第一个部分的：以前每份都由它那个 crate 的初始化函数按名字写入，碰巧没事；它的值成为数据之后，留下的可能是这份零（`tests/derive/app` 里宏 crate 的注册表 `PLUGINS` 是零，注册时崩溃；CI 上 97f3709 的自举在几个平台上卡住，很可能也是 std 的 static 在编译器里成了零）。现在只排这一部分自己的 static，别的 crate 的只当作依赖。

## 第三部分：只读数据、关联常量、导出小函数的函数体（设计，2026-12-07）

第一、二部分之后剩下的三件事，按从小到大的顺序做。

### 1. 只读的常量和 static 放进 DATA_CONST，收集器不扫描

- 现状：所有 static 和常量（`objdata::gen_data`）都在 DATA 里，它们的指针字都记进位图（`gcdata`），每轮开始扫描。
- 做法：一个常量或非 `mut` 的 static 放进 DATA_CONST（Go 的 rodata），不进位图，条件是：
  - 它的值是数据（第一、二部分求出来了；退回初始化代码的照旧在 DATA）；
  - 它没有分配的对象（第二部分的 `.aK`：`let mut v = CONST_VEC; v.push(x)` 会往那个对象里写堆指针，必须扫描）；
  - 它的类型里没有会通过 `&self` 修改自己的类型：原子类型和建在它们上面的 `Mutex`、`RwLock`、`Condvar`、`Once`、`OnceLock` 等（扩展 `staticdata::has_atomic`，按类型递归找 std 里这些定义）。
- 这样它的指针字只会指向字符串、函数、vtable、别的 static 和常量（都不在堆里，收集器本来就当作活的），不需要扫描。
- 选哪个段只由类型和值决定，所以各个部分各自生成的同一个常量（`codegen::static_def`：常量在用到的地方生成，合并时留第一份）段相同。
- 量：编译器和 std 的位图字数、每轮扫描 static 的时间（`gctrace`），编译器大小不变。
- 不做：把 DATA_CONST 真正设成只读页（Mach-O 现在是可读写的 `__DATA_CONST`）：写进去现在就是程序的错（不能给常量赋值），变成只读页以后，这样的错会直接崩溃而不是悄悄改掉值；可以以后单独做。
- 做法（2026-12-07）：`staticdata` 求出一个 static 时顺带定下 `StaticData::read_only`（没有对象，且 `frozen`：常量，或非 `mut`、类型里没有原子类型的 static）；`objdata::gen_data` 把它放进 DATA_CONST（`static_value` 带上段），不记进位图。`Mutex` 这类不用另外列出：它们的状态在一个单独分配的对象里（`inner: &MutexState`），值里有对象就不是只读。用 unsafe 通过 `&self` 改写自己字段的（网络 fd 的超时，整数）写的不是堆指针，不影响；往非 `mut` 的 static 里写堆指针本来就是错（同 Rust 的未定义行为）。
  - 量：编译器的 1218 个数据 static 里 722 个只读；要扫描的 `__data` 从 86,768 字节降到 10,592 字节（DATA_CONST 相应多了），可执行文件只因段对齐多 1.5 KB。
  - 测试：`tests/run/static_data.navi` 的 `read_only_data_across_collections`（收集之后读只读的常量和 static，`&CONST` 是同一个地址），在 gcminheap、gcverify、clobberdead、gcverify=2、staticwhole 下都过；`tools/test.sh` 用 `-d staticdata=` 检查哪些是只读（字符串表、指向别的 static 的、`&dyn`、常量），哪些不是（有对象的、`static mut`）。

### 2. 关联常量各自一个数据符号

- 现状：`Self::N`、`<T as Tr>::N` 每用一次就调用一次求值函数（`mir/expr.navi` 的 `DEF_ASSOC_CONST`），不内联，也不按整数折叠。
- 做法：和普通常量一样，每个关联常量的实例（定义加类型实参和 self 类型，同函数实例的键）是一个 static 符号，用的地方读它（`static_place`），值由第一、二部分的解释器求成数据；求不出来的在启动时由初始化代码算一次（同普通常量）。整数的关联常量，consteval 知道值的，直接是立即数（同 `known_int_const`）。
  - `codegen` 的 `statics`、`static_init`、`order_statics`，`lower::name_statics`，`objdata`，`staticdata` 的求值结果现在按定义的 id 记，改成按实例的键（普通常量、static 的实例就是它们自己）。符号名用 `symbols::symbol` 的实例名（同函数实例），各部分生成的同一个实例合并时留一份。
  - 泛型的（值依赖类型参数）按单态化的实例各一个；trait 的默认值同样。
- 量：编译器和 std 里关联常量的使用次数、变成数据的个数，编译器大小。
- 做法（2026-12-07）：
  - `codegen::Static`：一个 static 的存储（定义、键、类型、符号、初始化实例、求出的数据），`Plan::statics` / `static_by_key` 按键记（普通 static 和常量是 `item_key`，关联常量的实例是它初始化实例的键）；原来按定义 id 的 `static_init`、`static_data` 并进去。`lower::name_statics`、`objdata`、`rtgen`、`staticdata`（分配和重定位记键）都按键走；别的 crate 的 static 照旧在 `ext_statics`。符号：关联常量的实例按定义和类型实参命名（`canon_inst`，同函数实例），各部分生成的同一个实例合并时留一份。
  - MIR：读关联常量是带 `fn_ref` 的 `C_STATIC`（`assoc_place`；`place()` 里也是，`&Self::N` 是同一个地址）。单态化像函数常量一样给它找实例（`fn_const`、`with_ref` 保留种类），可达性同函数常量（trait 的项连带各 impl 的）；codegen 像函数常量一样把它解析到实例（`Ev::AssocStatic`），记在实例的 `static_sites` 里（`Plan::static_key`）。初始化函数里带指针的关联常量和 static 一样原地写（带写屏障）：那里不带 `fn_ref` 的 `C_STATIC` 是正在初始化的这个实例自己的 static。
  - 整数的、consteval 知道值的（没有类型参数；trait 的经具体类型解析到 impl 的那一项）是立即数（`known_assoc_int`）。consteval 不解析常量表达式里别的关联常量（`C::A + 1`），这样的照旧读数据。
  - 量：编译器多了 166 个关联常量实例的 static，162 个是数据（都只读，4 个读 `type_name` 之类退回代码）；可执行文件小 17 KB（18,457,456 → 18,440,384 字节）。
  - 测试：`tests/run/assoc_consts.navi`（固有的、trait 的各 impl 的、默认值、泛型的按类型、带指针的、取地址是同一个、退回代码的、收集之后），在 gcminheap、gcverify、clobberdead、gcverify=2、stackmove 下都过。

### 3. 导出数据带上小的非泛型函数的函数体

- 现状：导出数据（`navih::keep_items`）只留泛型函数、`const fn`、`#[inline]` 等的函数体；别的 crate 用到的非泛型函数只有声明。于是：
  - 用户 crate 里 `static M: Mutex = Mutex::new();`、`String::from("x")` 求不成数据（解释器没有函数体），退回初始化代码；
  - 别的 crate 的小函数（`String::len`、`Mutex::new` 这类）不能内联，只有标了 `#[inline]` 的能（`Program::templates`）。
- 做法（同 Go：导出数据带上可内联的函数体，代价按语法树算，默认预算 80 个节点）：
  - `navih::keep_items` 也保留"小"的非泛型函数的函数体：按语法树数节点（表达式、语句、模式各算一个），不超过预算（先取 80，量过再定）。只按语法树判断，写导出数据的两条路（编译时、编辑器）得到同样的结果。
  - 下游把这些函数体当作模板（同 `#[inline]` 的：`build_reachable` 只在用到时建 MIR，类型检查也是用到时才做），只用来内联和求值，从不生成代码（代码在定义它的 crate 的目标文件里）。内联用普通函数的大小上限（`MAX_SIZE`），不是 `#[inline]` 的上限。
  - 求值：解释器调用别的 crate 的函数时，有模板就执行模板。
- 量：导出数据大小（std 的 `.navih`）、编译器自举时间（下游多做的类型检查和建 MIR）、编译器大小（多内联了多少），以及用户 crate 里多少 static 变成数据。若编译时间明显变长，就收紧预算。
- 做法（2026-12-07）：
  - `navih::keep_items` 也留语法树节点（表达式、语句、模式）不超过 80 个的函数体（`small_body`；`#[inline(never)]` 的不留）。
  - 量过两种用法：
    - 把这些函数体都建成模板、也拿来内联：编译器冷编译（含 std）的 user 时间多约 15%（建模板约 6%，多内联约 7%），可执行文件大 120 KB，跑起来看不出更快。
    - 所以只有 `#[inline]` 的照旧建模板、拿来内联（`build_reachable`、`func`），别的只在求值时用到才建（`Program::eval_template`）。
  - 求值：解释器调用别的 crate 的函数时执行它的模板，放在一个不登记在 plan 里的实例里（`Interp::eval_inst`），里面的调用用到时才解析（`target`、`eval_target`：单态化做的实例、后端生成的内建函数、这个 crate 的函数、别的 crate 的模板，trait 的方法经具体类型到 impl 的那个；泛型的用单态化已有的实例）；解析不了的（vtable、模板里读关联常量、做 dyn 值）照旧退回代码。
  - 量（三次取平均）：编译器冷编译的 user 时间多约 2%（预算 40 时一样）；std 的导出数据 2.98 MB → 4.02 MB（预算 40 时 3.62 MB）；编译器大小不变。
  - 测试：`tools/test.sh` 的 `tests/packages/smallfn`：库单独编译（自己的缓存目录）时，程序里调用库的小函数（返回结构体的、`Mutex::new()`）的 static 是数据，调用 `#[inline(never)]` 函数的退回代码，程序输出正确。`tests/run/static_data.navi` 的 `MU`（`Mutex::new()`）现在也是数据。

### 校验

- 每一步：`tests/run/static_data.navi` 加用例（只读常量的读、取地址；`static` 的 `Mutex` 不进 DATA_CONST；关联常量：普通的、trait 的、泛型的、默认值；用户 crate 里 `Mutex::new()`、`String::from` 的 static 变成数据），运行时各模式和 stress 全过，stage2 == stage3。
- 第 3 步另外在 `tools/test.sh` 里加一个包：库里的小函数被程序内联（`-d` 打印内联的调用）、被 static 的初值调用并求成数据。
