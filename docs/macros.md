# 属性宏（设计）

## 目标

- 用户可以定义自己的属性宏，用 navi 写，写在函数、结构体、枚举、`impl` 块和 `extern` 块上：`#[wasm_export]`、`#[route(GET, "/users/:id")]`、`#[tracing::instrument]` 这一类。
- 第一个用户是 wasm 的导出（`docs/wasm-bindgen.md`）：`#[wasm_export]` 做成 std 里的一个普通属性宏，不写进编译器。
- 和派生宏（`docs/derive.md`）是同一套机制：宏是库 crate 里的函数，拿到条目的结构，用 `quote` 生成代码，在单独的进程里运行，结果缓存、存进导出数据、LSP 能看到。
- **只新增，不改写**：宏生成新的条目，原来的条目原样保留（只去掉宏自己的那个属性）。生成的代码只能引用原条目，不能替换它的函数体、签名或字段。
- 不做 Rust 的函数式宏（`foo!(...)`）和按 token 任意改写的属性宏。

为什么只新增：

- 原条目的签名和函数体不受宏影响。名字解析、签名收集、LSP 的跳转、补全和悬停都不必等宏展开，也不会因为宏改写了函数体而对不上源码。派生宏也是这样做的。
- 展开结果只依赖条目的语法结构，能按输入缓存，下游 crate 从 `.navih` 读出来，不用再跑宏。这是编译速度的前提。
- 想要的用法基本都能用新增实现：导出包装函数、注册表项（路由、命令、插件）、辅助类型、trait impl。要"包一层"的用法（计时、日志）改成生成一个包装函数，由用户调用或注册包装函数（Go 的做法本来就是显式包装）。

不打算支持的用法：改函数体（Rust 的 `#[tracing::instrument]` 在函数体外包一层）、改签名（`async-trait`）、删条目。将来真有需要，再单独设计。

## 定义和使用

属性宏是库 crate 里一个带 `#[attr_macro]` 的函数：

```navi
use std::macros::{Code, Error, Item, Attr, quote};

#[attr_macro(route)]
pub fn route(args: &Attr, item: &Item) -> Result<Code, Error> {
    let f = match item {
        Item::Fn(f) => f,
        _ => return Err(Error::at(args, "#[route] goes on a function")),
    };
    let method = args.arg(0)?.raw();        // GET
    let path: String = args.arg(1)?.string()?;  // "/users/:id"
    let name = f.ident();
    let reg = quote`__route_${name}`.ident();
    Ok(quote`
        #[register(::web::ROUTES)]
        static ${reg}: ::web::Route = ::web::Route {
            method: ::web::Method::${method},
            path: ${path},
            handler: ${name},
        };
    `)
}
```

- `#[attr_macro(name)]`：`name` 是用户写在条目上的属性名。宏函数的签名固定为 `fn(&Attr, &Item) -> Result<Code, Error>`，`Attr` 是属性本身（参数按写法给出，`FromAttrs` 照样能用），`Item` 是它所在的条目。
- 使用：和派生宏一样，经 `use` 引入（`use web::route;`），再写 `#[route(GET, "/users/:id")]`，或者写路径 `#[web::route(...)]`。属性宏和派生宏在同一个宏命名空间（`MACRO_NS`）里，没有全局注册表。
- 一个条目可以有几个属性宏，按书写顺序展开，彼此独立：每个宏都只看到原条目，看不到别的宏生成的代码。
- 宏函数和到它的各级模块都要是 `pub`；宏只能在别的 crate 里用，原因和派生宏一样。
- 宏在条目上认领的辅助属性（例如 `#[wasm_export]` 的参数上写的 `#[js(name = "x")]`）用 `#[attr_macro(name, attrs = [js])]` 声明，规则同派生宏的 `attrs`：没有被任何宏认领的未知属性报错。

## 宏看到什么：`std::macros::Item`

和派生宏一样，看到的是语法，不是类型检查后的类型：类型是写出来的 `TypeRef`，可以拆开。需要类型的地方就生成按 trait 分派的代码（`<T as ::std::js::FromJs>::from_js(v)`），交给类型检查器。

```navi
pub enum Item {
    Fn(FnInfo),          // 自由函数
    Type(TypeInfo),      // 结构体、枚举（派生宏的 TypeInfo）
    Impl(ImplInfo),      // impl 块（固有的或 trait 的）
    Extern(ExternInfo),  // extern 块
}
```

- `FnInfo`：名字和 `ident()`、可见性、所在模块的路径、泛型参数和约束、参数（每个参数的模式名、`TypeRef`、属性）、接收者（无、`self`、`&self`、`&mut self`）、返回类型（`TypeRef`，没写时是 `()`）、属性、文档、是否 `unsafe`、是否带函数体、位置。
- `ImplInfo`：自身类型（`TypeRef`）、trait（没有时为 `None`）、泛型和 where 子句、条目（`Vec<FnInfo>`，以及关联类型和常量的名字）、属性。
- `ExternInfo`：ABI 字符串（`"C"`、`"js"`）、`#[link(...)]` 等属性、声明的函数（`Vec<FnInfo>`，没有函数体）。
- `TypeInfo`：同派生宏。

`FnInfo` 等也是纯数据，可以序列化，编码同 `TypeInfo`（`compiler/src/derive/info.navi` 和 `std::macros` 的 `Dec` 各加一份）。

辅助：

- `f.call(args)`：生成调用原函数的表达式，路径从 crate 根写起（`crate::a::b::f(args)`），方法生成 `Self::f`。
- `f.params()` 的每一项可以插进 `quote`，生成参数的模式名。
- 原有的 `quote`、`Code`、`Error::at`、`FromAttrs`、`impl_for` 照用。

## 生成的代码能做什么

和派生宏相同的规则（生成的条目放进原条目所在的模块，外部 crate 的路径从 `::` 写起，不能生成 `use`、`mod`），再加三条：

1. **给无体的声明补上函数体**：`extern "js"` 块（以及以后别的只有声明的 ABI）里声明的函数，由块上的属性宏生成同名、同签名的 `fn`。编译器检查签名一致，然后把声明当作这个函数。这是"新增"的一个特例：用户写的是声明，宏补的是实现，不改写任何已有的代码。只有 ABI 不是 `"C"` 的 `extern` 块可以这样补；声明了却没人补的报错。
2. **注册表**（下一节）：生成 `#[register(path)]` 的 `static`。
3. **自定义段**：生成带 `#[link_section = "name"]` 的 `static`，值是字符串或字节串字面量。链接时把同名段的内容按 `static` 的路径排序后拼在一起，成为 wasm 模块里同名的自定义段。wasm 的 JS 绑定靠这个（`docs/wasm-bindgen.md`）。原生平台暂时不支持（报错），以后有需要再做成同名的只读数据段。

## 注册表：`#[register]`

路由、命令、插件、wasm 导出都要"把各处声明的东西收集成一张表"。Rust 用第三方的 `inventory`、`linkme` 实现，靠链接器的特殊段；navi 在链接前就知道整个程序，可以直接内置，和 `#[test]` 的收集同理。

```navi
// 声明注册表（在库里）
pub static ROUTES: std::registry::Registry<Route> = std::registry::Registry::new();

// 注册一项（任何依赖这个库的 crate，通常由宏生成）
#[register(::web::ROUTES)]
static __ROUTE_GET_USER: Route = Route { ... };

// 读取：整个程序的所有项，按项的符号名排序，顺序是确定的
for r in ROUTES.items() { ... }   // &[Route]
```

- `Registry<T>` 是 std 里的类型（`std::registry`），`items()` 返回 `&[T]`。
- 实现：编译器在收集条目时，为每个 `#[register(P)] static X` 生成一个 `static __NAVI_REGISTER_X: () = ::std::registry::Registry::add(&P, "X 的路径", X);`（`resolve/expand.navi` 的 `expand_register`）。它的初始化把 `X` 的值加进注册表，按 `X` 的路径插入到排好序的位置。静态变量的初始化本来就按依赖排序（同 Go），所以注册表和 `X` 先于它初始化。
- 没有代码引用这些 `__NAVI_REGISTER_` 静态变量，所以它们是根：整个程序一起编译时由 driver 加进 MIR 的根和代码生成的计划；单独编译的 crate 的对象里本来就有它们，合并（`merge.navi`）时按名字保留。
- 没有被链接进来的 crate 里的注册项不算，同 `#[test]`。项按路径排序，和 crate 的编译顺序、静态变量的初始化顺序无关，两次构建的结果相同。
- 注册在 `main` 之前、静态变量初始化时完成；初始化时就读注册表的静态变量可能只看到一部分（文档写明）。
- 用户也可以手写 `#[register]`，不一定要经过宏。

## 什么时候展开

同派生宏：语法层面展开，在解析函数体里的名字之前（`resolve/expand.navi`）。

1. 一个 crate 的条目收集完、所有 crate 的 `use` 解析完以后，在 `MACRO_NS` 里查找条目上的每个属性名；找到属性宏就记下请求，按宏 crate 分组。编译器认识的属性（`inline`、`cfg`、`test`……）不查。
2. 找不到的属性名，如果也不是哪个宏认领的辅助属性，就报错（现在对结构体、字段已经这样做，函数和 `impl` 上的未知属性以前是忽略的，这里一起改成报错；先在 std 和测试里清理，再打开）。
3. 每个宏 crate 编成一个程序（派生宏和属性宏共用同一个程序，`std::macros::serve` 按种类和名字分派），一次收到它的所有请求。
4. 生成的代码作为一个文件解析成条目，文件名是原文件名加上 `[attr X on f@位置]`，位置映射回用户的文件；条目收集进原条目所在的模块。
5. 之后的名字解析、签名收集、类型检查、MIR、代码生成对它们一视同仁；生成代码里的错误照常报，位置映射回用户代码，附上那行生成的代码。

`#[cfg]` 先于属性宏：被 `cfg` 去掉的条目不展开。

## 缓存、导出数据、工具

全部照派生宏：

- 回答按请求缓存（键是宏 crate 和它的依赖的缓存键、生成的 main、请求本身）。
- crate 单独编译时，生成的文件存进 `.navih`；读进来的 crate 不再展开，宏程序也不用跑。
- `navi expand` 同时打印派生和属性宏展开后的代码。
- LSP：跳到属性名去到宏函数；悬停显示展开结果；生成代码的错误显示在属性上。
- 宏必须是确定的（相同输入相同输出，不读写文件、不看时间和环境），文档写明，不强制。

## 和 Rust 的差别

| | Rust 过程宏 | navi 属性宏 |
|---|---|---|
| 输入 | token 流 | 解析好的结构（`FnInfo` 等），不用自己解析 |
| 输出 | 替换原条目的 token 流 | 新增的条目；原条目不变 |
| 能否改函数体、签名 | 能 | 不能 |
| 注册表 | 第三方（`inventory`、`linkme`），依赖链接器 | 内置 `#[register]` |
| 运行方式 | 编译器加载动态库 | 单独的进程（同派生宏） |
| 缓存 | 增量编译时多数重新展开 | 按输入缓存，存进 `.navih` |

## 分步计划

1. **`Item` 和展开流程**：`FnInfo`、`ImplInfo`、`ExternInfo` 及编码；`#[attr_macro]`；`resolve/expand.navi` 查找属性宏、按宏 crate 分组请求、解析生成的文件；`std::macros::serve` 分派属性宏；函数和 `impl` 上未知属性报错（先清理 std 和测试）。测试：`tests/derive` 加属性宏的 crate 和用例（生成包装函数、生成 impl、报错位置），`navi expand`。（已完成，2026-12-01：派生宏和属性宏的请求发给同一个宏程序，它的 main 调用新的 `std::macros::serve_all`，`serve` 保留给旧版编译器生成的 main；展开按轮进行，生成的代码里再用到的派生和属性宏在下一轮展开，最多 8 轮；`impl` 块里各个方法上的属性、参数上的属性还不检查也不传给宏（解析器还不支持参数属性），`FnInfo` 的参数属性暂时总是空的。测试：`tests/derive/macros` 的 `also_named`、`methods`、`tagged`，`tests/derive/app`、`tests/derive/bad`）
2. **注册表**：`std::registry::Registry`、`#[register]`、导出数据里记下注册项、生成程序时汇总；测试：多个 crate 注册到同一张表，顺序确定，被 `cfg` 去掉的不算。（已完成，2026-12-01：做法改成上面"注册表"一节写的运行时插入，不需要导出数据另记；测试：`tests/run/registry.navi`（本 crate、子模块、空表）、`tests/derive`（属性宏生成的注册、单独编译的库自己的注册，开关构建缓存各一次）、`tests/ui/register.navi`（报错）。顺带修了生成代码里名字解析错误的位置：解析条目时用条目自己的文件。）
3. **`#[link_section]`**：静态字节数组按段名拼接；wasm 的自定义段、原生的只读数据段；测试：读回段的内容。（已完成，2026-12-01：只做了 wasm；内容取自 `static` 的字面量（字符串、字节串、`*b"..."`），driver 从所有 crate 收集，链接后追加到模块末尾；原生目标上报错。测试：`tests/run/link_section.navi`。）
4. **给 `extern` 声明补函数体**：`extern "js"` 块的属性宏生成实现，签名检查，未补的报错。（已完成，2026-12-01：解析器只在块上接受 `extern "js"`，块里只能声明函数；这些声明自己不定义任何东西，展开结束后检查块所在的模块里有同名、参数和返回类型写法相同的函数（`resolve/expand.navi` 的 `check_js_decls`）。测试：`tests/derive` 的 `doubled`（实现）和 `lopsided`（签名不符），以及没有宏的块、`extern "js" fn` 的报错。）
5. **缓存、`.navih`、LSP**：照派生宏的做法接上，`tests/derive/session.jsonl` 加属性宏的用例。（已完成，2026-12-01：回答缓存、生成文件存进 `.navih` 在第 1 步已经和派生宏共用；`tests/derive/plugins` 是一个用属性宏的库，`tests/derive/app` 依赖它，单独编译后从导出数据读回生成的代码和注册；LSP 悬停显示属性宏展开的代码，跳转到宏函数。）

每一步跑全部测试、自举定点、wasm 测试，量 std 和编译器自举的编译时间：没有用属性宏的代码，编译时间不应该有可见的变化。
