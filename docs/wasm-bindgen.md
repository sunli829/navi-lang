# wasm 导出和 JS 绑定（设计）

## 目标

做到 Rust `wasm-bindgen` 的易用程度：navi 函数和类型直接给 JS 调用，参数自动转换，生成 JS 模块和 TypeScript 声明，JS 一侧直接 `import`。

```navi
// src/lib.navi
use std::js::wasm_export;

#[wasm_export]
pub fn greet(name: &str) -> String {
    `hello, ${name}`.to_string()
}

#[wasm_export]
pub fn sum(xs: Vec<f64>) -> f64 {
    xs.iter().sum()
}
```

```js
import init, { greet, sum } from "./mylib.js";
await init();
greet("navi");        // "hello, navi"
sum([1, 2, 3.5]);     // 6.5
```

- **js-wasm32 只构建库**：用户写 `src/lib.navi`，没有 `main`，同 Rust 的 `cdylib`。程序 crate（`src/main.navi`）以 js-wasm32 为目标时报错。原来照 Go 做的程序模式（`main` 运行起来，用 `std::js::Func` 把闭包挂到 JS 对象上，`docs/wasm.md`）去掉。
- `std::js` 的 `Value`、`Func` 照旧，在导出函数和启动函数里用（例如给 DOM 事件挂回调）。模块加载时要运行的代码写成 `#[wasm_export(start)]` 函数（同 wasm-bindgen 的 `#[wasm_bindgen(start)]`）。
- `navi test --target js-wasm32` 不受影响：测试程序由 `navi test` 生成，入口是测试框架自己的，不是用户的 `main`。
- `#[wasm_export]`、`#[wasm_import]` 是 std 里的属性宏（`docs/macros.md`），编译器只提供通用的机制：属性宏、注册表、自定义段、库模块的构建。
- 参照：Rust 的 `wasm-bindgen`（用法、生成的 JS 和 `.d.ts`、自定义段里放描述）；Go 1.24 的 `//go:wasmexport`（运行时在第一次调用前初始化、不运行 `main` 的库模式）。

## 现状

- 模块只导出 `run`、`resume`、`callback`、`memory`；JS 只能通过胶水 `navi_wasm.js` 的 `Navi` 类运行整个程序。
- JS 调用 navi 只有 `Func` 一种方式：胶水把调用记成一个事件，调用导出的 `resume`（或在 navi 调 JS 的过程中调用 `callback`），navi 的事件处理 G 运行闭包，闭包返回后结果交回 JS。参数和返回值都是 JS 值（引用表的下标），在 navi 一侧用 `std::js::Value` 读写。
- `navi build --target js-wasm32` 只为程序（有 `main`）生成模块，同时输出 `navi_wasm.js` 和 `index.html`；库 crate 只检查。参数和环境变量由页面经胶水传入（`run(argc, argv)`）。

## 怎么调用：沿用 Func 的事件机制

导出函数不直接做成 wasm 导出（Go 的 `//go:wasmexport` 是这样做的），而是走现有的 `Func` 路径：

- navi 的函数在 wasm 里都是可恢复的（`(resume) -> i32`，参数在 navi 的栈上），从 JS 直接进入要先建好 G 和栈，`Func` 的事件处理已经做了这件事，而且已经处理好嵌套调用（navi 调 JS、JS 又调 navi）和等待。
- 参数转换在 navi 一侧用 `std::js::Value` 做，JS 一侧的生成代码只负责把参数原样交给胶水，不需要按类型拷贝线性内存（wasm-bindgen 要这样做，是因为 Rust 没有 JS 值的引用表）。
- 代价是每次调用多一次事件分派和引用表的操作，比直接的 wasm 导出慢（量级是每次调用几微秒）。界面事件、偶尔的调用都不受影响；热循环应该整个放在 navi 里。以后如果需要，可以给只有数字参数的函数另加直接导出（Go 的做法），JS 一侧的用法不变。

## 类型转换：`ToJs` 和 `FromJs`

```navi
pub trait ToJs { fn to_js(&self) -> Value; }
pub trait FromJs: Sized { fn from_js(v: Value) -> Result<Self, JsError>; }
```

std 实现：

| navi | JS | TypeScript |
|---|---|---|
| `i8`…`i32`、`u8`…`u32`、`f32`、`f64` | number（越界、不是整数时 `from_js` 报错） | `number` |
| `i64`、`u64`、`isize`、`usize` | number（超过 2^53 时报错）；`#[js(bigint)]` 的参数和返回值用 BigInt | `number` / `bigint` |
| `bool` | boolean | `boolean` |
| `char` | 一个字符的 string | `string` |
| `String`、`&str` | string | `string` |
| `Vec<u8>`、`&[u8]` | `Uint8Array`（拷贝） | `Uint8Array` |
| `Vec<T>`、`&[T]`（`T` 实现了对应的 trait） | Array | `T[]` |
| `Option<T>` | `undefined` 或 `T`（`null` 也当作 `None`） | `T \| undefined` |
| `Result<T, E: Display>` | 返回 `T`；`Err` 时抛 `Error(e.to_string())` | `T` |
| `()` | `undefined` | `void` |
| `js::Value` | 原样 | `any` |
| `js::Func`、`fn` 值和闭包（参数） | function | 函数类型 |
| `HashMap<String, T>` | 普通对象 | `Record<string, T>` |
| 带 `#[derive(Serialize, Deserialize, ToJs, FromJs)]` 的类型 | 普通对象，按 serde 的表示方式 | `any`（第一版） |
| `#[wasm_export]` 的结构体（阶段②） | 对应的 JS class 的实例 | 类名 |

- 转换失败（类型不对、缺字段、越界）时，导出函数不运行，JS 一侧抛 `TypeError`，消息里带参数名。
- serde 那一行：`std::js::to_value` / `from_value` 经 serde 转换（同 Rust 的 `serde-wasm-bindgen`；实现上经过 `json::Value`），`#[derive(ToJs, FromJs)]` 生成调用它们的 `ToJs`/`FromJs`。宏只看得到语法，不知道一个类型有没有实现 serde，所以要写这两个派生，不能由 `#[wasm_export]` 自动选择。

## 阶段①：`#[wasm_export]` 函数和库模块

**宏生成什么**（对上面的 `greet`）：

```navi
// 包装：从 JS 值转换参数，调用原函数，转换结果
fn __wasm_export_greet(_this: ::std::js::Value, args: ::std::vec::Vec<::std::js::Value>)
    -> ::std::result::Result<::std::js::Value, ::std::js::JsError> {
    let name: ::std::string::String = ::std::js::arg(&args, 0, "name")?;
    ::std::result::Result::Ok(::std::js::ToJs::to_js(&crate::greet(&name)))
}

// 注册：运行时启动时把它登记成可调用的导出
#[register(::std::js::EXPORTS)]
static __WASM_EXPORT_greet: ::std::js::Export = ::std::js::Export {
    name: "greet",
    call: __wasm_export_greet,
};

// JS 和 TypeScript 片段，链接时拼进模块的自定义段
#[link_section = "navi.js"]
static __WASM_JS_greet: [u8; 64] = *b"export function greet(name) { return __call(\"greet\", [name]); }\n";
#[link_section = "navi.d.ts"]
static __WASM_DTS_greet: [u8; 46] = *b"export function greet(name: string): string;\n";
```

- 参数是 `&str`、`&[T]` 时，包装函数先转换成 `String`、`Vec<T>`，再传引用。
- `#[wasm_export(js_name = "greetUser")]` 改 JS 一侧的名字；参数上的 `#[js(bigint)]` 见上表。
- 只能用在 `pub`、非泛型、非 `unsafe` 的函数上，否则宏在属性的位置报错。

**运行时**：

- 模块初始化时把 `EXPORTS` 注册表里的项登记进 `std::js` 的导出表（名字 → 包装函数）。
- 胶水新增 `navi.callExport(name, this, args)`：和 `_callback` 一样记成事件，事件里是导出名而不是 `Func` 的编号；navi 一侧的事件处理 G 按名字找到包装函数运行。
- 和 `Func` 一样：调用是同步的，导出函数不能阻塞（不能等 channel、`sleep`、等 JS 的 Promise）；编译器能看出来的阻塞在编译期报错，经过函数指针、`dyn` 的阻塞在调用时抛 `Error`，写明在等什么、停在哪些函数（`docs/effects.md`）。要阻塞的用阶段④。

**库模块**（没有 `main`，同 Rust 的 `cdylib`、Go 的 `-buildmode=c-shared`）：

- 库 crate（`src/lib.navi`）用 `navi build --target js-wasm32` 构建时，输出一个 wasm 模块，不再只是检查。程序 crate 以 js-wasm32 为目标时报错：`js-wasm32 builds libraries: put the code in src/lib.navi and export it with #[wasm_export]`。
- 入口 `run(argc, argv)` 换成 `init`：初始化 runtime（g0、堆、主 G、`static` 的初始化、注册导出），运行 `#[wasm_export(start)]` 函数（最多一个，可以没有），然后返回 JS；runtime 一直保持运行，等待调用和定时器，不会因为没有 `main` 而退出。和 Go 的 `_initialize` 相同。
- 没有命令行：`std::env::args()` 为空，`std::env::var` 都没有值。
- `std::process::exit` 结束 runtime；之后再调用导出函数抛错。
- 没有初始化就调用导出函数时报错（Go：`wasmexport function called before runtime initialization`）。生成的 JS 模块里的 `init()` 负责这件事，正常用法碰不到。

**`navi build` 的输出**（库模块，`--target js-wasm32`）：

```
target/mylib.wasm      模块（navi.js、navi.d.ts 两个自定义段不放进模块）
target/mylib.js        ES 模块：胶水 + 各导出的片段 + init
target/mylib.d.ts      TypeScript 声明
```

- `mylib.js` 的默认导出是 `init(input?)`：`input` 可以是 wasm 的 URL、`Response`、`ArrayBuffer` 或 `WebAssembly.Module`，省略时用 `new URL("mylib.wasm", import.meta.url)`（同 wasm-bindgen 的 `--target web`）。
- 原来给程序用的 `navi_wasm.js`（`Navi` 类和 `run`）和 `index.html` 不再输出，胶水并进 `mylib.js`。
- 生成 JS 的是 `navi build` 的链接后一步：读出两个自定义段，拼上胶水，写文件，再把这两个段从模块里去掉。这一步不认识任何具体的导出，只拼接宏生成的片段。

**测试**：

- `tests/wasm/export_lib/`：一个库 crate 导出各种参数类型的函数，测试页 `import` 生成的模块调用它们，比较结果和抛出的错误；`.d.ts` 和期望的文件比较。
- `navi test` 需要支持这种"库 + JS 测试页"的用例：`tests/wasm` 下带 `test.html` 的目录，由测试运行器（`crate::wasmrun`）用测试页代替默认页。
- 现有的 `tests/wasm/*.navi` 和 `tools/wasm_test.sh` 跑的 `tests/run` 照旧：测试程序的入口由测试框架提供，`crate::wasmrun` 照旧加载它（测试专用的入口和页面留在 `navi test` 里，不再对用户输出）。
- 宏生成的条目都带 `#[cfg(target_os = "js")]`，原生平台上等于什么都没生成，同一份代码可以在原生平台上测试。

## 阶段②：结构体和 `impl` 导出成 JS class

```navi
#[wasm_export]
pub struct Counter { n: i64 }

#[wasm_export]
impl Counter {
    #[js(constructor)]
    pub fn new(start: i64) -> Counter { Counter { n: start } }
    pub fn incr(&mut self) -> i64 { self.n += 1; self.n }
    #[js(getter)]
    pub fn value(&self) -> i64 { self.n }
}
```

```js
const c = new Counter(10);
c.incr();     // 11
c.value;      // 11
c.free();     // 可选：立即释放；不调用的话由 FinalizationRegistry 释放
```

- 结构体上的宏生成：句柄表的登记（navi 一侧 `std::js` 有一张 `句柄 → &mut T` 的表，持有对象，GC 不会回收）、`ToJs`/`FromJs`（转成和取回 JS class 实例：实例里只存句柄）、JS class 的骨架和 `.d.ts`。
- `impl` 上的宏为每个 `pub` 方法生成包装函数，按接收者从句柄表取出对象：`&self`、`&mut self` 取引用，`self` 取出拷贝；返回 `Self` 的关联函数是静态方法，`#[js(constructor)]` 的那个是构造函数；`#[js(getter)]`、`#[js(setter)]` 生成属性。
- 释放：JS 实例被回收时 `FinalizationRegistry` 调用胶水，胶水通知 navi 从句柄表里删掉这一项，对象之后由 GC 回收。`free()` 立即删除，之后再用这个实例抛错。
- 对象在 navi 一侧是普通的 GC 对象：导出函数可以把同一个对象既返回给 JS，又存在 navi 的数据结构里，不存在 Rust 那种所有权的问题（wasm-bindgen 里 JS 拿走的对象 Rust 不能再用）。
- 参数和返回值里可以直接写 `Counter`、`&Counter`、`&mut Counter`、`Option<Counter>`、`Vec<Counter>`。

## 阶段③：`#[wasm_import]`：带类型的 JS 导入

```navi
#[wasm_import(js_namespace = "console")]
extern "js" {
    fn log(s: &str);
}

#[wasm_import(module = "./util.js")]
extern "js" {
    fn format_date(ms: f64, locale: &str) -> String;
    #[js(name = "Chart")]
    type Chart;                          // 不透明的 JS 类型，内部是 js::Value
    #[js(constructor)]
    fn new_chart(el: &js::Value) -> Chart;
    #[js(method)]
    fn draw(this: &Chart, data: &[f64]);
}
```

- `extern "js"` 块里只有声明；块上的宏为每个声明生成实现（`docs/macros.md` 的"给无体的声明补上函数体"）：参数用 `ToJs` 转换，经 `std::js` 调用（`js_namespace` 下的全局对象，或 `module` 指定的 ES 模块的导出），结果用 `FromJs` 转回；JS 抛异常时 panic（同现在的 `Value::call`）。
- `module = "./util.js"`：生成的 JS 模块在开头 `import * as __m0 from "./util.js"`，并把模块对象交给 navi（`init` 时登记），`std::js` 从那里取函数。
- `type Chart;` 生成一个包着 `js::Value` 的新类型，实现 `ToJs`/`FromJs`，`.d.ts` 里用对应的类型名。
- 返回 Promise 的 JS 函数：声明成返回 `js::Promise<T>`，`.wait()` 停下当前 G 等结果（std 内部本来就有等 Promise 的辅助，`docs/wasm.md` 第 8 节；这里公开出来）。

## 阶段④：会阻塞的导出函数返回 Promise

navi 的并发是阻塞式的，导出函数里常常要用到阻塞的 API（`http::Client`、`sleep`、channel）。Rust 要写 `async fn`；navi 不需要改函数的写法：

```navi
#[wasm_export(promise)]
pub fn fetch_title(url: &str) -> Result<String, http::Error> {
    let body = http::get(url)?.text()?;     // 阻塞，在自己的 G 上等
    Ok(title_of(&body))
}
```

```js
const t = await fetch_title("https://example.com");
```

- `#[wasm_export(promise)]`：JS 一侧返回 Promise，`.d.ts` 写成 `Promise<string>`；`Err` 时 Promise 被拒绝。
- 实现：胶水创建 Promise，记下它的 resolve 和 reject，再发出事件；事件处理 G 为这次调用启动一个新的 G，自己立刻返回，所以 JS 的调用马上返回 Promise。新 G 运行完包装函数后，通过一个导入把结果交给胶水，胶水 resolve 或 reject。
- 返回 Promise 的方式要写明（`promise`），不根据函数体自动判断：TypeScript 的类型要在构建时确定，函数会不会阻塞编译器也判断不了。没写 `promise` 的导出函数阻塞了照样报错（阶段①）。
- 同时进行的多个调用各自在自己的 G 上运行，用 channel、锁协调，和原生平台上一样。

## 分步计划和验证

前提：`docs/macros.md` 的第 1–4 步（属性宏、注册表、自定义段、给 `extern` 声明补函数体）。

1. **阶段①**：`ToJs`/`FromJs` 和 std 的实现、经 serde 的转换器、`EXPORTS` 注册表和运行时登记、胶水的 `callExport`、库模块的 `init` 入口和 `start` 函数、`navi build` 输出 `.js` 和 `.d.ts`、`#[wasm_export]` 宏；程序 crate 以 js-wasm32 为目标时报错，`docs/wasm.md` 里程序模式的部分（入口、参数和环境变量、输出的文件）改掉；`tests/wasm/export_lib`（各种类型、转换错误、`start`、`.d.ts` 比较）。（2026-12-01 完成：`std::js` 拆成 `js/web.navi`（只在 js-wasm32 上）、`js/convert.navi`（`ToJs`、`FromJs`、`JsError`、`EXPORTS`、`lib_main`）和 `js/export.navi`（宏，所有目标都编译）；库模块的入口是生成的 `navi_lib_main`（调用 `std::js::lib_main`：运行 `start` 函数，然后一直等待导出被调用）；导出调用走事件，编号 -2，名字经 `js_event_export` 取，错误经 `js_event_throw` 交回；`navi wasm-page <目录> <脚本>` 在无头浏览器里运行一个模块脚本，`tools/wasm_test.sh` 用它跑 `tests/wasm/export_lib/test.js`，并比较 `.d.ts`。经 serde 的转换是 `to_value`/`from_value` 和 `#[derive(ToJs, FromJs)]`。参数上的 `#[js(...)]` 属性还不支持（解析器还不支持参数属性）。顺带修了一个各后端都有的问题：C 函数（和 wasm 导入）返回的有符号窄整数被符号扩展，而 navi 在寄存器里把窄整数统一按零扩展保存，`atoi("-1") == -1` 为 false（`tests/run/c_narrow.navi`）。）
2. **阶段②**：句柄表、class 的生成、`FinalizationRegistry` 释放、`free()`；测试：构造、方法、getter/setter、释放后使用报错、同一对象在 JS 和 navi 两侧共享。（2026-12-01 完成：结构体上的宏生成句柄表（`std::js::Handles`）、`std::js::Class` 的实现、`ToJs`/`FromJs`（按值是拷贝，`ref_to_js`/`ref_from_js` 是对象本身）和释放用的导出 `<类名>.__free`；`impl` 块上的宏为每个 `pub` 函数生成包装和注册，方法的导出名是 `<类名>.<名字>`，构造函数是 `<类名>.constructor`，setter 是 `<类名>.set:<属性>`。JS 一侧：结构体的片段定义 `export class`，构造函数调用 `__construct`；`impl` 块的片段用 `__method`、`__getter`、`__setter`、`__static` 把函数挂到类上（类还没定义时先记下，所以片段的顺序无所谓）；`__class` 给类加上 `__wrap`，胶水的 `js_instance` 用它为 navi 返回的对象生成实例，实例注册到 `FinalizationRegistry`。TypeScript：类的声明里只有宽松的构造函数和 `free()`，方法和属性用 interface 合并，静态函数用 namespace 合并。自由函数的参数和结果里的类在 `.d.ts` 里还是 `any`（宏只看得到语法，不知道一个名字是不是导出的类）。测试：`tests/wasm/export_lib` 的 `Counter`。）
3. **阶段③**：`extern "js"`、`module` 导入、不透明类型、`js::Promise`；测试：调用测试页提供的 ES 模块，异常变成 panic。（2026-12-01 完成：`#[wasm_import]`（`js_namespace`、`module`）是 std 的属性宏；`extern "js"` 块里可以写 `type Name;`（解析成没有字段的单元结构体，块本身不定义它，展开后检查有没有同名的结构体），宏把它生成为包着 `js::Value` 的结构体（`js_value()`、`ToJs`、`FromJs`）；每个函数按 `#[js(name, method, getter, setter, constructor)]` 生成实现，参数用 `ToJs`，结果用 `std::js::import_result`（类型不对时 panic）；`module` 的块在生成的 JS 里加一条 `import * as`，模块对象经 `__modules` 交给胶水，navi 用 `std::js::module(spec)` 取。`js::Promise<T>` 的 `wait()` 停下当前 G（`http::Client` 原来的等待函数挪到 `std::js`）。非 js 目标上这些声明不定义任何东西，也不检查。测试：`tests/wasm/export_lib` 的 `Math` 和 `util.js`（构造、方法、getter、setter、函数）；`Promise` 留到阶段④（在会阻塞的导出函数里测）。）
4. **阶段④**：`promise` 导出；测试：导出函数里 `sleep`、channel、`http::Client`（用测试服务器的 fetch 端点），并发的多个调用，拒绝的 Promise。（2026-12-01 完成：生成的 JS 用 `__callAsync` 建 Promise，把它的 resolve 和 reject 作为前两个参数传给包装函数；包装函数同步转换参数（出错时 JS 一侧拒绝），再起一个绿色线程运行函数，用 `std::js::settle` 兑现或拒绝。测试：`tests/wasm/export_lib` 的 `slow_add`（sleep）、`after`（等 `util.js` 的 Promise）、`refuse`（`Err`）、`gather`（多个绿色线程和 channel），同时进行的调用，参数错误的拒绝。`http::Client` 的 fetch 在 `tests/wasm/fetch.navi` 里已有测试，这里没有重复。）

每个阶段：本地 Firefox 跑 `tools/wasm_test.sh`、全部原生测试、自举定点；CI 的 js-wasm32 job（Chrome）通过。文档：`docs/wasm.md` 加一节指向本文，`spec/std-diff.md` 记下 `std::js` 新增的接口。
