# Navi 语言规范（草案）

> 状态：按 [docs/ownership.md](../docs/ownership.md) 改写的目标语言（2026-12-07，阶段 A）。所有权、借用、生命周期、没有 GC、没有运行时、`async`/`await`。在阶段 I 完成之前，编译器实现的仍是旧语义（带 GC，见 git 历史里的本文件）。
> 和 Rust std 的差异单独记录在 [std-diff.md](std-diff.md)。

总原则：**语义和 Rust 一致**。所有权和借用、生命周期、`Drop`、`Send`/`Sync`、`async`/`await` 的规则都同 Rust；Rust 程序员不用查文档就能读懂 navi，也能把 Rust 代码改动不多地搬过来。和 Rust 不同的地方只有这几类：
- 用模板字符串和普通函数代替宏（`format!`、`println!`、`assert!` 等）；没有 `macro_rules!`，元编程用派生宏和属性宏
- 为了编译速度和工具链的简单做的取舍：只有一种构建模式、只链接动态库、自己的后端和链接器
- 标准库带一个最小的异步执行器，以及 Go 标准库那样的网络、HTTP、TLS、编码等模块

## 1.1 词法

- **源文件**：UTF-8，扩展名 `.navi`
- **注释**：`//`、`/* */`（可嵌套）；文档注释 `///`（写在条目前面）、`//!`（写在 crate 或模块开头）
  - 行号指令（同 Go）：行首的 `//line 路径:行:列` 表示下一行是该文件的第几行、从第几列开始（`//line 路径:行` 不改列号）；之后的报错、panic 和 `#[track_caller]` 的位置都按它换算。供生成代码用（如 doctest）
- **标识符**：`[A-Za-z_][A-Za-z0-9_]*`，暂不支持 Unicode 标识符；原始标识符 `r#match`
- **关键字**（同 Rust 2021，加上 `async`、`await`、`dyn`）：
  `as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod move mut pub ref return self Self static struct super trait true type unsafe use where while`
- **保留字**（现在不用，留给以后）：
  `abstract become box do final macro override priv try typeof unsized virtual yield`（`union` 同 Rust，只在 `union` 条目开头是关键字，别处可以作名字，如 `HashSet::union`）
- **整数字面量**：`42`、`1_000_000`、`0xff`、`0o17`、`0b1010`；带后缀的写法如 `10u8`、`3i64`、`7usize`
- **浮点字面量**：`1.5`、`2e10`、`1.0e-3f32`
- **字符**：`'a'`、`'\n'`、`'\u{1F600}'`，类型是 `char`（Unicode 标量值）
- **字节**：`b'a'`，类型是 `u8`
- **普通字符串**：`"hello\n"`，**不做插值**，类型是 `&'static str`
  - 原始字符串：`r"C:\path"`、`r#"含 "引号""#`
  - 字节串：`b"abc"`，类型是 `&'static [u8; 3]`（同 Rust）
- **模板字符串**：`` `hello ${name}` ``，详见 1.13
- **转义**：`\n \r \t \\ \0 \' \" \x7f \u{...}`；模板字符串里另外有 `` \` `` 和 `\${`
- **生命周期和标签**：`'a`、`'static`、`'_`（生命周期，见 1.3）；`'outer:`（循环标签）。两者写法相同，按位置区分（同 Rust）

## 1.2 基本类型

| 类型 | 说明 |
|---|---|
| `i8 i16 i32 i64 isize i128` / `u8 u16 u32 u64 usize u128` | 整数；它们的字面量最大到 `u64::MAX`，更大的值用运算得到（如 `u128::MAX`、`1 << 100`） |
| `f32 f64` | 浮点 |
| `bool` | `true` / `false` |
| `char` | 4 字节的 Unicode 标量值 |
| `()` | 单元类型 |
| `!` | never 类型（`panic(..)`、`loop {}`、`return` 的类型） |

- 以上都是 `Copy`（见 1.3）
- 无后缀的整数字面量默认推断为 `i32`，浮点默认为 `f64`，与 Rust 相同
- **整数溢出**：一律检查，溢出就 panic（同 Swift；Rust 只在 debug 构建检查）；要回绕时显式用 `wrapping_*`，另外有 `checked_*`、`saturating_*`、`overflowing_*` 方法
- **只有一种构建模式**（同 Go）：没有 debug / release 之分，也没有 `cfg(debug_assertions)`，`debug_assert` 和 `assert` 一样一直生效；可执行文件总是带调试信息（DWARF），`navi build -s` 去掉它（同 Go 的 `-ldflags=-s`）
- **类型转换**只能用 `as`，没有隐式的数值转换

## 1.3 所有权、借用与生命周期（同 Rust）

```rust
let t: (i32, &str) = (1, "a");          // 元组
let a: [u8; 4] = [0; 4];                // 定长数组
let s: &[u8] = &a[1..3];                // 切片：借用 a 的一段
let b: Box<Point> = Box::new(Point { x: 1.0, y: 2.0 });   // 堆上的值，b 拥有它
let p: &Point = &b;                     // 共享借用
let q: &mut Point = &mut pt;            // 独占借用
let r: *const u8 = s.as_ptr();          // 原始指针，只能在 unsafe 中解引用
let f: fn(i32) -> i32 = double;         // 函数指针（不带捕获）
let cb: extern "C" fn(i32) -> i32 = callback;   // C 函数指针
let d: &dyn Display = &pt;              // trait 对象：(数据指针, vtable)
```

**所有权**
- 每个值有唯一的所有者（一个变量、一个字段、容器里的一个元素）。赋值、传参、返回把值 **move** 给新的所有者，原来的变量之后不能再用（编译错误：使用了已移动的值）
- 实现了 `Copy` 的类型按位拷贝，原变量仍可用：基本类型、`&T`、原始指针、函数指针，以及元素都是 `Copy` 的元组和数组；自己的类型用 `#[derive(Clone, Copy)]`（所有字段都是 `Copy`，且没有实现 `Drop`）
- 需要深拷贝时显式 `.clone()`（`Clone` trait）
- 部分移动：可以 move 走结构体的某个字段，之后不能再整体使用这个结构体，其余字段仍可用；实现了 `Drop` 的类型不能部分移动
- 控制流各分支的移动状态取并集（某个分支 move 了，之后就算"可能已移动"，不能用）

**`Drop`**
- 所有者离开作用域时，值被 drop：先调用它的 `Drop::drop`（如果实现了），再依次 drop 各个字段（按声明顺序）
- 一个作用域里的变量按声明的**逆序** drop；临时值在所在语句结束时 drop（`let` 的初始化表达式里，被借用后绑定的临时值延长到变量的作用域，同 Rust 2024）
- 被 move 走的值不再在原处 drop；只在部分分支里 move 的，由编译器生成的 drop 标志决定是否 drop
- 提前释放用 `std::mem::drop(x)`；不想 drop 用 `std::mem::forget` 或 `ManuallyDrop`
- 资源（文件、套接字、锁）在 `Drop` 里释放，没有 `defer` 和 `close()`

**借用**
- `&T`：共享借用，同时可以有多个；`&mut T`：独占借用，存在期间不能有别的借用，也不能通过所有者访问
- 借用不能比被借用的值活得长；借用存在期间不能 move 或 drop 被借用的值
- 借用的范围按实际使用推断（NLL：借用在最后一次使用之后结束，不是在作用域结束时）
- 方法调用自动借用（`v.len()` 是 `Vec::len(&v)`）；`&mut` 的再借用（把 `&mut T` 传给收 `&mut T` 的函数后，原引用还能继续用）；两阶段借用（`v.push(v.len())` 合法）
- **内部可变性**：通过 `&T` 修改，只能经过 `Cell`、`RefCell`、`Mutex`、`RwLock`、原子类型、`OnceCell`/`OnceLock`（它们都建在 `UnsafeCell` 上）

**生命周期**
- 引用类型带生命周期：`&'a T`、`&'a mut T`；函数和类型可以有生命周期参数：`fn longest<'a>(x: &'a str, y: &'a str) -> &'a str`、`struct Parser<'a> { src: &'a str }`
- **省略规则**（同 Rust）：参数里每个省略的生命周期各是一个新参数；只有一个输入生命周期时，输出的省略生命周期就是它；有 `&self` / `&mut self` 时，输出用 `self` 的
- `'static`：活到程序结束（字符串字面量、`static`、`Box::leak` 的结果）；`'_` 是让编译器推断的匿名生命周期
- 约束：`T: 'a`（`T` 里的引用都至少活到 `'a`）、`'a: 'b`；隐含约束（`&'a T` 蕴含 `T: 'a`）
- 方差（协变、逆变、不变）按类型的结构推导，同 Rust（`&'a T` 对 `'a` 和 `T` 协变，`&'a mut T` 对 `T` 不变，`Cell<T>` 对 `T` 不变，函数参数逆变）
- 高阶约束：`for<'a> Fn(&'a T) -> &'a U`（闭包参数里的引用省略时就是这个意思）
- `dyn Trait` 和 `impl Trait` 的生命周期：`Box<dyn Trait>` 默认 `+ 'static`，`&'a dyn Trait` 默认 `+ 'a`；返回位置的 `impl Trait` 捕获作用域里的所有生命周期参数（同 Rust 2024）

**堆和共享**
- `Box<T>`：独占地拥有堆上的值；`Box<dyn Trait>`、`Box<[T]>`、`Box<str>`
- `Rc<T>`（单线程引用计数）、`Arc<T>`（原子引用计数，可跨线程），`Weak<T>` 打破环；`Rc<RefCell<T>>`、`Arc<Mutex<T>>` 是共享可变状态的常用写法
- **没有 GC**：环形的 `Rc` 引用会泄漏（同 Rust）

**大小未知的类型**
- `str`、`[T]`、`dyn Trait` 是动态大小类型，只能放在指针后面（`&str`、`Box<[T]>`、`Arc<dyn Trait>`）
- 泛型参数默认 `T: Sized`，要接受它们时写 `T: ?Sized`

**字符串和集合**
- `&str` 借用一段 UTF-8；`String` 拥有自己的缓冲区
- `Vec<T>`、`String`、`HashMap` 等拥有自己的元素，赋值是 move，`.clone()` 得到独立的副本；`drop` 时释放元素和缓冲区
- **可空**：没有 null。`Option<&T>`、`Option<Box<T>>` 的 `None` 在内存里就是空指针，不额外占空间
- `union`（同 Rust）：给 FFI 用，读字段要 `unsafe`

## 1.4 条目（item）

```rust
// 函数
pub fn add(a: i32, b: i32) -> i32 { a + b }
fn main() { ... }
fn main() -> Result<(), Error> { ... }      // main 也可以返回 Result

// 常量与全局变量
const MAX: usize = 1024;
const TABLE: [u32; 4] = make_table();       // 调用 const fn，在编译期求值
static GREETING: &str = "hello";            // 只读的全局变量：类型必须是 Sync
static COUNTER: AtomicUsize = AtomicUsize::new(0);   // 可变的全局状态用内部可变性
static CONFIG: LazyLock<Config> = LazyLock::new(load_config);   // 第一次使用时初始化
static mut RAW: i64 = 0;                    // 读写要 unsafe（同 Rust）

// 结构体
struct Point { x: f64, y: f64 }
struct Meters(f64);                         // 元组结构体
struct Unit;                                // 单元结构体
struct Parser<'a> { src: &'a str, pos: usize }   // 带生命周期参数

// 枚举（代数数据类型）
enum Shape {
    Circle { r: f64 },
    Rect(f64, f64),
    Empty,
}
enum Color { Red = 1, Green = 2 }           // 显式判别值

// 联合（FFI 用）
#[repr(C)]
union IntOrFloat { i: u32, f: f32 }

// 类型别名
type Result<T> = std::result::Result<T, Error>;

// 模块（见 1.10）
mod parser;                                 // 加载 parser.navi 或 parser/mod.navi
mod util { pub fn clamp(x: i32) -> i32 { ... } }   // 内联模块

// 外部函数（FFI）
extern "C" {                                // 不写 #[link]：系统的 C 库
    fn write(fd: i32, buf: *const u8, n: usize) -> isize;
}
#[link(name = "z")]                         // 别的动态库（见 1.16）
extern "C" {
    fn crc32(crc: u64, buf: *const u8, len: u32) -> u64;
}
#[export_name = "navi_cb"]
extern "C" fn callback(x: i32) -> i32 { x }
```

- **可见性**：同 Rust，`pub`、`pub(crate)`、`pub(super)`；不写就是对当前模块及其子模块可见
- `const` 和 `static` 的初始值必须能在编译期求出（同 Rust）：字面量、`const fn` 调用、引用别的常量和 static。`const fn` 只允许纯计算：不能分配堆内存、不能做 IO、不能调用非 `const fn`；求值有步数上限。运行时才能算出的全局值用 `LazyLock`（第一次使用时）或 `OnceLock`（运行中设一次）
- `static` 的类型必须实现 `Sync`；`static mut` 的读写和取引用都要 `unsafe`，由程序员保证没有数据竞争（同 Rust；通常应该用原子类型或 `Mutex` 代替）
- 常量每次使用都是一份新的值（同 Rust）；`static` 是唯一的一个地址

## 1.5 impl 与 trait

```rust
impl Point {
    pub fn new(x: f64, y: f64) -> Self { Point { x, y } }   // 关联函数
    pub fn len(&self) -> f64 { (self.x * self.x + self.y * self.y).sqrt() }
    pub fn scale(&mut self, k: f64) { self.x *= k; self.y *= k; }
    pub fn into_tuple(self) -> (f64, f64) { (self.x, self.y) }  // 拿走 self
}

pub trait Figure: Debug {                   // 超 trait
    type Unit;                              // 关联类型
    const SIDES: u32;                       // 关联常量
    fn area(&self) -> f64;
    fn describe(&self) -> String { `area ${self.area()}`.to_string() }   // 默认方法
}

impl Figure for Circle {
    type Unit = Meters;
    const SIDES: u32 = 0;
    fn area(&self) -> f64 { 3.14159 * self.r * self.r }
}

impl<T: Display + ?Sized> ToString for T {  // blanket impl
    fn to_string(&self) -> String { `${self}`.to_string() }
}

impl Drop for TempFile {                    // 析构
    fn drop(&mut self) { let _ = std::fs::remove_file(&self.path); }
}
```

- 方法的接收者：`self`、`&self`、`&mut self`、`self: Box<Self>`、`self: Rc<Self>`、`self: Arc<Self>`、`self: Pin<&mut Self>`（同 Rust）；方法调用自动取引用和自动解引用
- 固有 impl（`impl Point`）只能写在定义这个类型的 crate 里
- trait impl 遵守孤儿规则（同 Rust 的 RFC 2451）：trait 是本 crate 定义的；或者按 self 类型、trait 的类型参数的顺序，至少有一个本地类型（本 crate 的 struct、enum，`&` / `&mut` / `Box` 包住的本地类型，`dyn` 本地 trait），并且在第一个本地类型之前不出现没被别的类型包住的类型参数
- **impl 不允许重叠**；不支持特化
- **`Drop`**：不能直接调用 `x.drop()`（用 `std::mem::drop(x)`）；实现了 `Drop` 的类型不能是 `Copy`；泛型类型的 `Drop` 不能比类型本身多出约束（同 Rust）
- **auto trait**（同 Rust）：`Send`（可以把所有权交给别的线程）、`Sync`（`&T` 可以给别的线程）、`Unpin`（可以从 `Pin` 里移出）按类型的字段自动推导；原始指针、`Rc`、`Cell` 等让包含它们的类型不实现相应的 trait。手动声明：`unsafe impl Send for T {}`；负 impl `impl !Send for T {}` 只有 std 能写
- **`Copy` 和 `Clone`**：`Copy` 是标记 trait（要求同时实现 `Clone`），只能给所有字段都是 `Copy` 的类型实现
- **trait 对象**：`dyn Trait`，只有"可做成 dyn"的 trait 才能用（同 Rust 的 dyn compatibility）：方法没有自己的类型参数、接收者是 `&self`/`&mut self`/`Box<Self>` 等、不按值使用 `Self`，或者标了 `where Self: Sized`（这样的方法不能经 dyn 调用）
- trait 里可以写 `async fn` 和返回 `impl Trait` 的方法（同 Rust 1.75）

## 1.6 泛型

```rust
fn largest<T: PartialOrd>(xs: &[T]) -> &T { ... }
fn print_all<I>(it: I) where I: Iterator, I::Item: Display { ... }
struct Stack<T> { items: Vec<T> }
impl<T: Clone> Stack<T> { fn peek(&self) -> Option<T> { ... } }
enum Tree<K: Ord, V> { Leaf, Node(Box<Tree<K, V>>, K, V, Box<Tree<K, V>>) }
fn first_word<'a>(s: &'a str) -> &'a str { ... }
fn apply<F>(f: F) where F: for<'a> Fn(&'a str) -> &'a str { ... }

fn evens(v: &[i32]) -> impl Iterator<Item = i32> + '_ { ... }   // 返回位置的 impl Trait
fn sum(it: impl Iterator<Item = i32>) -> i32 { ... }             // 参数位置的 impl Trait

let v = parse::<i64>("42");                 // turbofish
let n = <T as Figure>::SIDES;               // 完全限定路径
```

- 泛型函数体**在定义处只检查一次**，只能使用约束里 trait 提供的方法和运算符；报错位置就在写错的地方
- 支持：trait 约束、生命周期参数和约束、`where`、`+` 组合约束、`?Sized`、默认方法、关联类型和关联常量、blanket impl、`impl Trait`（参数、返回、trait 方法的返回）、带自己类型参数的方法、默认类型参数、const 泛型（`struct Matrix<const R: usize, const C: usize>`，参数类型是整数、`bool` 或 `char`；还不支持含参数的常量表达式，如 `[T; N + 1]`）、高阶约束 `for<'a>`
- 以后再做：泛型关联类型（GAT）、特化
- **闭包和 `Fn` trait**（同 Rust）：`Fn`、`FnMut`、`FnOnce`。只读捕获变量的闭包实现 `Fn`，修改捕获变量的实现 `FnMut`，把捕获的值 move 走（比如返回它、传给收所有权的函数）的只实现 `FnOnce`；要擦除具体闭包时用 `&dyn Fn(A) -> B`、`Box<dyn FnMut(A) -> B>`；`fn(A) -> B` 是函数指针，只能装不带捕获的函数和闭包
- 泛型全量单态化：每组具体类型实参各生成一份代码（同 Rust；docs/mono.md）。生命周期不参与单态化

## 1.7 表达式

所有块都是表达式，最后一个不带分号的表达式就是块的值。

```rust
// 字面量与构造
Point { x: 1.0, y }                         // 字段简写
Point { x: 0.0, ..origin }                  // 结构体更新语法（origin 中没写出的字段被 move 或拷贝过来）
Shape::Rect(1.0, 2.0)
[1, 2, 3]   [0u8; 256]   (a, b)   ()
`(${p.x}, ${p.y})`                          // 模板字符串，类型是 fmt::Arguments（见 1.13）

// 运算符（优先级和结合性同 Rust）
-x  !b  *p  &x  &mut x
a * b / c % d    a + b - c    a << 2 >> 1    a & b ^ c | d
a == b  a != b  a < b  a <= b  a > b  a >= b
a && b  a || b
x as u64
a..b  a..=b  ..b  a..  ..                   // 区间
x = y   x += 1   x -= 1   x *= 2   x /= 2   x %= 3   x &= m   x |= m   x ^= m   x <<= 1   x >>= 1
f()?                                        // 错误传播
fut.await                                   // 等待 Future（只能在 async 里，见 1.11）

// 访问
p.x   t.0   v[i]   s[1..3]   obj.method(a)   Type::assoc(a)   crate::path::func()

// 控制流（都是表达式）
let y = if x > 0 { 1 } else { -1 };
let z = match shape { Shape::Circle { r } => r, _ => 0.0 };
let w = loop { if done() { break 42; } };
'outer: for i in 0..10 { for j in 0..10 { if j == i { continue 'outer; } } }
while n > 0 { n -= 1; }
for (i, x) in v.iter().enumerate() { ... }
for x in &mut v { *x += 1; }                // 独占借用每个元素
for s in names { ... }                      // 拿走 names 的每个元素（names 被 move）
if let Some(x) = opt { ... } else { ... }
while let Some(x) = stack.pop() { ... }
let Some(x) = opt else { return; };         // let-else
if let Some(x) = a && let Ok(y) = f(x) && y > 0 { ... }   // let 链（同 Rust 2024），while 里也可以用

// 闭包
let add = |a: i32, b: i32| -> i32 { a + b };
let inc = |x| x + 1;
let print_it = || println(`${s}`);          // 借用 s
let push_it = || v.push(1);                 // 独占借用 v（闭包是 FnMut）
let owned = move || consume(s);             // move 进闭包（FnOnce）

// 异步
let f = async { fetch(url).await };         // async 块，类型实现 Future
let g = async move { use_it(s).await };     // move 捕获

// unsafe
let b = unsafe { *raw_ptr };
```

- **闭包的捕获**（同 Rust 2021）：按使用方式捕获每个用到的路径（`a.b.c` 而不是整个 `a`）：只读的共享借用、修改的独占借用、被 move 走的按值捕获；写了 `move` 时一律按值捕获（`Copy` 的拷贝）。传给别的线程的闭包通常要 `move`（`thread::spawn` 要求 `F: 'static + Send`）
- `?` 用于 `Result<T, E>` 和 `Option<T>`，错误值通过 `From` trait 自动转换（同 Rust）
- 运算符重载通过 `std::ops` 里的 trait：`Add Sub Mul Div Rem Neg Not BitAnd BitOr BitXor Shl Shr` 和对应的 `*Assign`、`Index IndexMut`；比较用 `std::cmp` 的 `PartialEq PartialOrd`。二元运算符的 trait 按值收参数（同 Rust），非 `Copy` 的操作数会被 move
- `==` 比较的是值（通过 `PartialEq`）；比较地址用 `std::ptr::eq(a, b)`
- **`Deref` / `DerefMut`**（同 Rust）：方法调用时沿 `Deref` 链自动解引用；解引用强制转换（期望 `&str` 的地方可以传 `&String`，期望 `&[T]` 的地方可以传 `&Vec<T>`、`&Box<[T]>`）
- 没有 `++` / `--`，没有三元运算符

## 1.8 语句与绑定

```rust
let x = 5;                  // 不可变绑定
let mut y: i64 = 0;         // 可变绑定
let (a, b) = pair;          // 解构（pair 的非 Copy 部分被 move 进 a、b）
let x = x * 2;              // 允许遮蔽（shadowing）
(a, b) = (b, a);            // 解构赋值（同 Rust）：元组、数组/切片、结构体、元组结构体，可以嵌套，可以用 _ 和 ..
P { x, y: v[i], .. } = p;   // 目标可以是变量、字段、下标、*p；先求右边，再从左到右赋值
let _guard = lock.lock().unwrap();   // 在作用域结束时 drop（这里是解锁）
let _ = f();                // _ 不绑定：f() 的结果在这条语句结束时就 drop
```

- 语句以 `;` 结束；`if`、`match`、`loop`、`for`、`while` 和块作为语句时可以不写分号
- 给变量重新赋值时，旧值先被 drop
- 变量在声明它的块结束时 drop（逆序，见 1.3）；`let _x = ...` 绑定，`let _ = ...` 不绑定（立即 drop）
- 使用前必须初始化（`let x; if c { x = 1 } else { x = 2 }` 合法）

## 1.9 模式匹配

```rust
match v {
    0 => ...,                               // 字面量
    1 | 2 | 3 => ...,                       // 多选
    4..=9 => ...,                           // 区间
    n @ 10..=99 => ...,                     // 绑定 + 子模式
    n if n < 0 => ...,                      // 守卫
    _ => ...,                               // 通配
}
match p {
    Point { x: 0.0, y } => ...,             // 结构体模式，字段简写
    Point { x, .. } => ...,                 // 忽略其余字段
}
match &shape {                              // 匹配引用：绑定是引用（match ergonomics）
    Shape::Circle { r } => ...,             // r: &f64
    Shape::Rect(w, h) => ...,
    Shape::Empty => ...,
}
match t { (0, _) => ..., (x, y) => ... }
match s { [] => ..., [first, .., last] => ..., [x] => ... }   // 切片模式
match opt { Some(ref name) => ..., None => ... }   // ref：借用而不 move
match name { "admin" => ..., _ => ... }     // 字符串字面量模式
```

- `match` 必须穷尽，编译器做穷尽性检查；前面的分支已经覆盖的分支给出警告 `unreachable pattern`（不影响编译，同 Rust）。有守卫的分支不算覆盖；或模式只要有一个分支可达就不警告。std 里的警告不显示；命中构建缓存时照样再打印一遍
- **绑定方式**（同 Rust 2021）：按值匹配时，绑定 move 或拷贝被匹配的部分（被 move 的部分在原值里不能再用）；匹配引用时，绑定自动变成引用（`&` 或 `&mut`，match ergonomics）；`ref`、`ref mut` 显式借用
- 模式可以用在 `let`、函数参数、`if let`、`while let`、`let-else`、`for` 里
- 没有 `matches!`，判断"是否匹配"用 `if let` 或 `match`

## 1.10 crate、模块与导入（同 Rust）

```
myapp/
  navi.toml              # [package] name = "myapp"；[dependencies] ...（必须有）
  navi.lock              # git 依赖的 commit（navi 写）
  target/                # 构建输出（navi build 写到 target/myapp）
  src/
    main.navi            # 程序 myapp 的根
    lib.navi             # 库的根（可以和程序同在一个包里）
    bin/
      tool.navi          # 另一个程序 tool（或 bin/tool/main.navi）
    parser.navi          # mod parser;
    parser/
      lexer.navi         # 在 parser.navi 里写 mod lexer;
      ast.navi
  tests/
    cli.navi             # 集成测试：每个文件单独编译，可以 use 本 crate（库）
```

```rust
mod parser;                                 // 声明子模块
mod tests { use super::*; #[test] fn t() { ... } }   // 内联模块

use std::fmt::{self, Display};
use crate::parser::{Parser, Token as Tok};
use super::util::*;                         // glob 导入
pub use crate::parser::Ast;                 // 重新导出
```

- **crate 是编译单位**，也是孤儿规则和 `pub(crate)` 的边界；crate 之间不能循环依赖，crate 内的模块可以互相引用
- 文件查找规则同 Rust：`mod foo;` 加载 `foo.navi` 或 `foo/mod.navi`
- 路径以 `crate::`、`self::`、`super::`、外部 crate 名或 `std::` 开头；`::名字::...`（同 Rust 2018）从 crate `名字`（依赖、std，或本 crate 自己）的根找起，不受同名的局部模块和导入影响，派生宏生成的代码必须这样引用外部 crate（docs/derive.md）
- **条件编译**：`#[cfg(target_os = "windows")]` 可以加在条目和 `mod` 声明上，`#![cfg(...)]` 写在文件开头作用于整个模块。可用的条件有 `target_os`、`target_arch`、`test`（`feature = "..."` 目前恒为假；只有一种构建模式，所以没有 `debug_assertions`，见 1.2）
- **依赖**写在 `navi.toml` 的 `[dependencies]` 里（写法同 Cargo），可以是本地路径，也可以是 git 仓库的某个 tag（或 `rev = "完整 commit"`，都不写就是默认分支）：

  ```toml
  [dependencies]
  foo = { path = "../foo" }
  bar = { git = "https://github.com/x/bar", tag = "v1.2.0" }
  ```

  - 键名就是代码里用的名字（`use bar::...`），可以和依赖自己的包名不同；依赖必须是库 crate（`src/lib.navi`），依赖的依赖按它自己的 `navi.toml` 递归加载，路径相对于写它的 crate
  - 依赖以源码形式和程序一起编译（同 Go），没有二进制库
  - 同一个仓库的不同版本可以同时存在（同 Cargo）：它们是不同的 crate，类型互不相同；报错时第二个版本显示为 `bar@v1.3.0`
  - git 依赖解析到的 commit 记在项目根目录（workspace 的根目录）的 `navi.lock` 里，应提交进仓库：tag 被挪动也不改变构建；`navi update` 重新解析所有 tag
  - 也可以写 `{ workspace = true }`，从 workspace 的 `[workspace.dependencies]` 继承（见下）；不支持 Cargo 那样从 registry 取版本（`foo = "1.0"`）
  - `[dev-dependencies]`（写法同上，同 Cargo）只给测试用：单元测试（`#[test]`、`#[cfg(test)]` 里的代码）、`tests/` 下的文件、文档测试、基准测试能用，`navi build` / `navi run` 不读也不拉取它们，程序和库的普通代码里用不了。开发依赖可以反过来依赖本包（测试辅助包）：这时单元测试里的本包是另编的一份，开发依赖用的是普通的那份
  - `navi build` 和 `navi test` 会自动拉取缺少的依赖（需要装有 git），检出放在缓存目录的 `pkg/` 下（或 `NAVI_PKG`），所有项目共用；语言服务器只用已经拉取的
- **项目**（同 Cargo）：
  - 一个包就是一个带 `navi.toml` 的目录，`[package]` 的 `name` 必填（字母、数字、`_`、`-`，不以数字开头；代码里 `-` 写成 `_`）。navi 从当前目录（或命令给的目录）往上找最近的 `navi.toml`
  - `[package]` 还可以写 `version`、`description`、`authors`（字符串数组）、`license`、`repository`、`homepage`（同 Cargo），代码里用 `std::build::package_version()`、`package_description()`、`package_authors()`（以 `, ` 连接）、`package_license()`、`package_repository()`、`package_homepage()`（和 `package_name()`）取到，是调用所在 crate 的包的（同 Cargo 的 `CARGO_PKG_*`）；构建时从外面传值用 `navi build --var 名字=值`（`run`、`test` 也可以），代码里 `std::build::var("名字")` 得到 `Option<&str>`（名字要写字面量；同 Go 的 `-ldflags -X`）。这些在编译时就是常量，改了版本或 `--var` 的值会重新编译用到它们的 crate
  - 单个 `.navi` 文件不需要 `navi.toml`，可以直接 `navi build x.navi` / `navi run x.navi` / `navi test x.navi`（同 `go run x.go`），但不能有依赖
  - 一个包可以有一个库（`src/lib.navi`）和多个程序（同 Cargo 的自动发现）：`src/main.navi` 是以包名命名的程序，`src/bin/名字.navi`、`src/bin/名字/main.navi` 是程序 `名字`。每个库、每个程序是一个 crate；有库时每个程序都依赖它，用包名引用（`-` 写成 `_`）。别的包依赖这个包时用的是它的库，只有程序的包不能被依赖
  - `navi new 名字` / `navi init`（`--lib` 建库，`--vcs none` 不建 git 仓库）创建包：`navi.toml`、`src/main.navi`（或 `src/lib.navi`）、`.gitignore`，不在 git 仓库里时 `git init`
  - `navi build` 把每个程序写到项目根目录的 `target/程序名`（`-o` 另指一个；`--bin 名字` 只编那一个），库只做检查；要编的目标有多个时（工作区的成员、一个包的程序），先把它们共用的 crate 各编一次，再同时编各个目标（`-j N`，默认 CPU 数），报错按目标顺序打印；`navi run [-- 参数]` 构建并运行，包里有多个程序时要用 `--bin 名字` 选一个；`navi test` 运行库和每个程序的单元测试（`#[test]`；`--bin 名字` 只跑那个程序的）、`tests/*.navi` 集成测试和库的文档测试：集成测试每个文件是一个单独的 crate，能用包的依赖，包有库时还能 `use` 它，每个程序的路径在环境变量 `NAVI_BIN_EXE_程序名` 里（同 Cargo 的 `CARGO_BIN_EXE_`）。`navi test a.navi b.navi dir ...` 可以给多个路径（最后一个参数不是文件或目录时是过滤串），照 `go test` 每个路径一个进程并行（`-j N`，默认 CPU 数），按路径顺序打印结果；`-timeout 时长`（默认 10m，`0` 不限）超时的测试程序被杀掉；测试程序和 `navi build` 一样走构建缓存。一个测试程序里的 `#[test]` 照 Rust 并行运行（`navi test -- --test-threads=N`，默认 CPU 数），每个测试的输出和 panic 消息被捕获，只在失败时打印（`-- --nocapture` 照常输出）
- **workspace**（同 Cargo）：根目录的 `navi.toml` 写 `[workspace]`：

  ```toml
  [workspace]
  members = ["app", "crates/*"]      # * 匹配一段路径里的任意字符
  exclude = ["crates/old"]
  default-members = ["app"]          # 根目录下不带 -p 时只处理它们（不写是全部）

  [workspace.dependencies]
  regex2 = { git = "https://github.com/x/regex2", tag = "v1.2.0" }
  util = { path = "crates/util" }    # 路径相对于 workspace 根目录

  [workspace.package]                # 成员可以继承的包信息
  version = "2.1.0"
  authors = ["Navi"]
  ```

  - 成员的 `navi.toml` 写 `regex2 = { workspace = true }`，版本只在根目录写一次
  - 成员的 `[package]` 里写 `version.workspace = true`（或 `version = { workspace = true }`）就取 `[workspace.package]` 的值，`description`、`authors`、`license`、`repository`、`homepage` 同样；`name` 不能继承。`std::build::package_version()` 等给出继承后的值
  - 整个 workspace 共用根目录的一个 `navi.lock` 和 `target/`
  - 在根目录运行 `navi build` / `navi test` 处理 `default-members`（没写时是全部成员），`-p 名字` 选任何一个成员；在成员目录（或它下面）运行只处理这个成员
  - 根目录可以只有 `[workspace]`，也可以同时有 `[package]`，自己也是一个成员
  - 在 workspace 下面、但既不在 `members` 也不在 `exclude` 里的 crate 是错误；`navi new` 在 workspace 里创建 crate 时把它加进 `members`
  - git 依赖的仓库本身是 workspace 时，用其中和键名同名的成员（同 Cargo）
- **为了编译速度**（crate 粒度比 Go 的包粗，所以 crate 内部也要并行）：
  - crate 内所有文件并行解析
  - 先收集所有条目的签名，再并行检查各个函数体
  - 后端按函数并行
  - M9 加上 crate 内以函数为粒度的增量缓存


## 1.11 并发与异步

**线程**（同 Rust，OS 线程）：

```rust
use std::{sync::{mpsc, Arc, Mutex}, thread};

let h = thread::spawn(move || heavy(42));   // 一个 OS 线程，h: JoinHandle<i32>
let r = h.join().unwrap();                  // 等它结束并拿到返回值（它 panic 时是 Err）

let counter = Arc::new(Mutex::new(0));
let c = Arc::clone(&counter);
thread::spawn(move || { *c.lock().unwrap() += 1; });   // guard drop 时解锁

let (tx, rx) = mpsc::channel::<String>();   // 无界；mpsc::sync_channel(n) 有界
let tx2 = tx.clone();
thread::spawn(move || tx2.send("hi".to_string()).unwrap());
drop(tx);                                   // 所有 Sender 都 drop 后，接收端收完就结束
for msg in rx { println(msg); }

thread::scope(|s| {                         // 作用域线程：可以借用外面的局部变量
    s.spawn(|| sum(&data[..half]));
    s.spawn(|| sum(&data[half..]));
});
```

- `thread::spawn` 要求闭包 `F: FnOnce() -> T + Send + 'static`、`T: Send + 'static`；`thread::scope` 的线程可以借用作用域外的变量，作用域结束前全部 join
- **数据竞争在编译期排除**：跨线程共享要 `Sync`（`&T` 给别的线程），转移所有权要 `Send`。`Rc`、`Cell`、`RefCell`、原始指针不是 `Send`/`Sync`，跨线程用 `Arc`、`Mutex`、`RwLock`、原子类型
- 同步原语（同 Rust）：`Mutex<T>`、`RwLock<T>`（`lock()` 返回 guard，guard drop 时解锁；持有锁的线程 panic 后锁被"毒化"，`lock()` 返回 `Err`）、`Condvar`、`Barrier`、`Once`、`OnceLock`、`LazyLock`、`atomic`、`mpsc`（`Sender` 可以 `clone`，`Receiver` 只有一个；所有 `Sender` drop 后 channel 关闭）
- **线程里的 panic 只结束这个线程**：`join()` 返回 `Err`；主线程 panic 时进程以退出码 101 结束（同 Rust）
- 没有绿色线程、没有调度器、没有 `select` 关键字

**异步**（同 Rust 的 `async`/`.await`）：

```rust
use std::{future::Future, task, time::Duration, net::TcpListener};

async fn handle(mut s: TcpStream) -> std::io::Result<()> {
    let mut buf = [0u8; 1024];
    let n = s.read(&mut buf).await?;
    s.write_all(&buf[..n]).await
}

fn main() -> std::io::Result<()> {
    task::block_on(async {                  // 在 std 的执行器上运行一个 Future
        let l = TcpListener::bind("127.0.0.1:8080").await?;
        loop {
            let (s, _) = l.accept().await?;
            task::spawn(handle(s));         // 并发运行，不等它结束
        }
    })
}
```

- `async fn f() -> T` 的类型是 `fn f() -> impl Future<Output = T>`；`async { .. }`、`async move { .. }` 块是 Future；`.await` 只能写在 `async` 函数和块里，等待一个 `IntoFuture`
- Future 是惰性的：不被 poll 就不运行；编译器把 `async` 的函数体变换成状态机，跨 `.await` 存活的局部变量放在状态机里，状态机的地址在被 poll 之后不能变（`Pin`）
- `std::future`：`Future`、`IntoFuture`、`ready`、`pending`、`poll_fn`；`std::task`：`Context`、`Poll`、`Waker`、`RawWaker`、`Wake`；`std::pin`：`Pin`、`pin!` 的函数版本 `pin::pin`
- **std 带一个最小的执行器**（和 Rust 不同：Rust 的 std 不带，靠 tokio 这样的库）：
  - `task::block_on(fut)`：在当前线程上运行 fut 直到完成，返回它的结果；第一次调用时启动执行器
  - `task::spawn(fut)`：在执行器的工作线程上并发运行（`fut: Future + Send + 'static`），返回 `JoinHandle`（它本身也是 Future）；`task::spawn_blocking(f)` 把阻塞的调用放到单独的线程池
  - 多线程的工作窃取调度，工作线程数默认是 CPU 数（`NAVI_WORKERS` 可改）；反应器用 epoll（Linux）、kqueue（macOS）、IOCP（Windows）
  - 异步 IO（docs/async.md）：`std::net`（`TcpListener`、`TcpStream`、`UdpSocket`，同 tokio::net）、`std::process`（`Command`，同 tokio::process）、`io::stdin()` 只有异步的；`std::time` 的 `sleep`、`timeout`、`interval` 是异步的；`std::fs` 和标准输出、错误是同步的（同 Rust）；`AsyncRead`/`AsyncWrite` 同 tokio
  - 组合（同 futures crate 的函数）：`future::join(a, b)`、`join3`、`join_all(iter)`；`future::select(a, b)`（`a`、`b` 要 `Unpin`）返回 `Either`：先完成的那个的值和另一个 future
- `async` 的 trait 方法：trait 里可以写 `async fn`（同 Rust 1.75）

## 1.12 错误处理与 panic

- 可恢复的错误用 `Result<T, E>` 和 `?`；`Option<T>` 也可以用 `?`
- ``panic(`bad value ${x}`)``：类型是 `!`。默认**展开**当前线程的栈（同 Rust）：逐帧 drop 各帧里活着的值；没有被捕获就打印消息和栈回溯，结束这个线程（主线程时结束进程，退出码 101）
- 捕获 panic 用 `std::panic::catch_unwind(f)`（`f: FnOnce() -> R + UnwindSafe`）：返回 `Result<R, PanicPayload>`；`resume_unwind(payload)` 重新抛出
- **`panic = "abort"`**：在 navi.toml 的 `[profile]` 里写 `panic = "abort"`，panic 时打印消息后直接结束进程，不展开、不 drop（同 Rust）；代码更小
- drop 过程中再次 panic 时进程中止（同 Rust）；panic 不能穿过 `extern "C"` 函数的边界，到那里进程中止
- 数组越界、除以零、整数溢出、`unwrap()` 失败、`RefCell` 的重复可变借用，都会 panic

## 1.13 模板字符串（字符串插值，JS 写法）

```rust
let name = "navi";
let s: String = `hello ${name}!`.to_string();   // 插值调用 Display；String 要显式转
let t = `sum = ${a + b}, first = ${v[0]}`;  // ${} 里可以是任意表达式
let d = `${point:?}`;                       // : 后面是格式说明：? 调用 Debug
let p = `${point:#?}`;                      // 多行美化的 Debug
let f = `${pi:.3} ${n:>8} ${n:08} ${n:x} ${n:#b}`;   // 精度、对齐、补零、进制（规则同 Rust）
let m = `第一行
第二行 ${x}`;                               // 可以跨行，换行原样保留
let e = `价格 \${price}，反引号 \``;        // 转义
```

- 只有反引号字符串会插值，`"..."` 里的 `${` 就是普通字符
- **格式说明的分隔**：`${...}` 里最外层的单个 `:` 之后是格式说明。`::` 路径不受影响；如果表达式本身在最外层含有单个 `:`（比如带类型标注的闭包），就给表达式加括号
- 编译器在编译期把模板展开成对 `fmt::Formatter` 的直接调用，运行时不再解析格式
- 标签模板（JS 的 `` tag`...` ``）只有 `` quote`...` ``（`std::macros::quote`，写派生宏时生成代码用，见 docs/derive.md）：模板的文字是代码，`${x}` 插入 `x` 的代码（`std::macros::ToCode`），不能带格式说明；编译器检查模板的括号是否配对


**模板字符串的类型总是 `fmt::Arguments<'a>`**，不随上下文变化（相当于 Rust 的 `format_args!`）：
- 它是一个**惰性格式化对象**：`${}` 里的表达式在创建时就求值，`Arguments` **借用**这些值（不 move 也不拷贝），写入时才格式化。所以它活不过被借用的值，借用期间这些值也不能被修改（借用检查保证）
- `fmt::Arguments` 实现了 `Display`。打印、断言、panic 这类函数的参数是 `impl Display`，所以 ``println(`x=${x}`)`` 和 ``f.write_fmt(`...`)`` 都直接写到输出，不会先构造中间的 `String`
- **要 `String` 时显式转换**：``let s = `...`.to_string();``（相当于 Rust 的 `format!`）。没有隐式转换，期望 `String` 的地方写模板字符串是类型错误
- 临时值的生命周期按 Rust 2024 的规则：``let a = `${f()}`;`` 里 `f()` 的结果被延长到 `a` 的作用域

**每种格式说明对应一个 trait**，给自己的类型实现对应的 trait 就能用在插值里（同 Rust）：

| 写法 | trait | 内置 derive |
|---|---|---|
| `${x}` | `fmt::Display` | 无（必须手写） |
| `${x:?}` / `${x:#?}` | `fmt::Debug` | `#[derive(Debug)]` |
| `${x:x}` / `${x:X}` | `fmt::LowerHex` / `fmt::UpperHex` | 无 |
| `${x:o}` / `${x:b}` | `fmt::Octal` / `fmt::Binary` | 无 |
| `${x:e}` | `fmt::LowerExp` | 无 |

- 格式说明只有上表这一组固定写法，编译期就检查；类型没实现对应的 trait 时，报错指向 `${}` 的位置
- 实现了 `Display` 的类型自动获得 `to_string()`（blanket impl）

**为自己的类型实现插值**：
```rust
use std::fmt::{self, Display, Debug, Formatter};

struct Point { x: f64, y: f64 }

impl Display for Point {
    fn fmt(&self, f: &mut Formatter) -> fmt::Result {
        f.write_fmt(`(${self.x}, ${self.y})`)   // 模板在这里是 fmt::Arguments，不分配
    }
}

// Debug 一般用 derive；要手写时用 Formatter 的辅助方法，它们会自动处理 {:#?} 的多行缩进
impl Debug for Point {
    fn fmt(&self, f: &mut Formatter) -> fmt::Result {
        f.debug_struct("Point").field("x", &self.x).field("y", &self.y).finish()
    }
}

// 支持宽度、对齐等格式说明
struct Name(String);
impl Display for Name {
    fn fmt(&self, f: &mut Formatter) -> fmt::Result {
        f.pad(&self.0)                     // 按 ${n:>10}、${n:*^10} 的要求补齐
    }
}

let p = Point { x: 1.0, y: 2.0 };
println(`p = ${p}, debug = ${p:?}`);       // p = (1, 2), debug = Point { x: 1.0, y: 2.0 }
let s: String = p.to_string();
```

`Formatter` 的 API（名字和签名同 Rust）：
- 写入：`write_fmt(Arguments)`、`write_str(&str)`；`fmt::Write` trait 另有 `write_char(char)`
- 读格式说明：`width()`、`precision()`、`align()`、`fill()`、`alternate()`（`#`）、`sign_plus()`
- 套用格式说明：`pad(&str)`、`pad_integral(..)`
- Debug 辅助：`debug_struct`、`debug_tuple`、`debug_list`、`debug_set`、`debug_map`
- `fmt::Result` 就是 `Result<(), fmt::Error>`，可以用 `?`

## 1.14 标准库：照搬 Rust std

没有单独的 `core` 和 `alloc`，只有一个 `std` crate（`core`、`alloc` 里的东西都在 `std` 的同名路径下）。没有运行时：程序从系统的入口启动，`main` 之前只设置命令行参数和 panic 的处理。

**设计规则**：

1. **照搬 Rust std**：模块路径、类型名、trait 名、方法名、参数顺序、返回类型、生命周期都和 Rust 一样，比如 `Option::ok_or`、`Vec::extend_from_slice`、`str::split_whitespace`、`HashMap::entry`、`Mutex::lock`。Rust 文档里查得到的东西，在 navi 里写法相同
2. **宏改成函数**：
   - `println!` 系列 → `std::io::{print, println, eprint, eprintln}`（参数是 `impl Display`，所以 `println("hi")` 也可以）
   - `panic!` → `std::panic::panic`；`assert!` 系列 → `std::panic::{assert, assert_msg, assert_eq, assert_ne}`；`todo!`、`unimplemented!`、`unreachable!` → 同名函数
   - `format!` → 模板字符串加 `.to_string()`；`format_args!` → 模板字符串本身；`write!` → `w.write_fmt(`...`)`
   - `vec![..]` → `Vec::from([..])`；`include_str!`、`include_bytes!` → `std::{include_str, include_bytes}`（编译器认识的 std 函数：参数必须是字符串字面量，路径相对于调用所在的文件；调用编译成文件内容的常量，被包含的文件计入缓存键）；`pin!` → `std::pin::pin`
   - 以上都在 prelude 里
   - `panic`、`assert` 系列带 `#[track_caller]`，编译器自动传入调用位置
3. **比 Rust std 多的**：最小的异步执行器（见 1.11）；Go 标准库那样的模块：`std::http`、`std::tls`、`std::json`、`std::regex`、`std::log`、`std::cli`、`std::csv`、`std::compress`、`std::crypto`、`std::base64`/`hex`、`std::chrono`、`std::rand`、`std::url`、`std::serde`（照常用的 Rust crate 的 API，见 std-diff.md 第 10 节）
4. **元编程**用派生（`#[derive(...)]`，见 docs/derive.md）和属性宏（docs/macros.md），没有运行时反射；序列化照搬 serde（`std::serde`），`std::json`、`std::csv` 建在它上面
5. **每一处和 Rust 不同的地方**，都在 `spec/std-diff.md` 里列出来
6. **约束的写法同 Rust std 的习惯**：一个类型参数只有一个约束时写在参数上（`fn max<T: Ord>`、`I: IntoIterator<Item = T>`）；有参数带多个约束（`T: Hash + Eq`），或约束里用到同一条目的另一个类型参数（`A: PartialEq<B>`）时，这个函数或 impl 的约束全部写到 `where` 里
- 分配：`std::alloc`（`GlobalAlloc`、`Layout`），默认用系统的 `malloc`/`free`（Windows 是 `HeapAlloc`），`#[global_allocator]` 可以换（同 Rust）；分配失败时调用 `handle_alloc_error`（中止）
- 编译器内建函数在 `std::intrinsics`，只有 std 能用

## 1.15 属性

| 属性 | 作用 |
|---|---|
| `#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]` | 编译器内置的派生（同 Rust）；`Serialize`、`Deserialize`（`std::serde`）、`FromAttrs`（`std::macros`）和用户的派生宏要先 `use` |
| `#[derive_macro(Name, attrs = [ns, ...])]` | 把库 crate 里的一个 `pub fn(&std::macros::TypeInfo) -> Result<Code, Error>` 定义成派生宏 `Name`（docs/derive.md） |
| `#[test]`、`#[bench]` | 只有 `navi test` / `navi bench` 才会编译；`navi test` 运行测试时设置环境变量 `NAVI` 为 navi 自身的路径（同 Cargo 的 `CARGO`） |
| `#[should_panic]`、`#[should_panic(expected = "...")]` | 测试必须 panic（同 Rust） |
| `#[ignore]`、`#[ignore = "原因"]` | 测试默认不运行（同 Rust）；`navi test -- --ignored` 只运行被忽略的，`-- --include-ignored` 全部运行 |
| `#[cfg(...)]`、`#![cfg(...)]` | 条件编译 |
| `#[inline]`、`#[inline(never)]`、`#[cold]` | 内联提示 |
| `#[track_caller]` | 隐式传入调用位置 |
| `#[caller_args]` | 和 `#[track_caller]` 一起用：调用位置还带着调用处参数的原文（`Location::args()`）；`assert` 用它打印 `assertion failed: 条件` |
| `#[path = "文件"]`（写在 `mod 名字;` 上） | 模块的文件（同 Rust）；`$OUT_DIR/` 开头是包的构建脚本输出目录里的文件 |
| `#[repr(C)]`、`#[repr(u8)]`、`#[repr(transparent)]` | 内存布局 |
| `#[global_allocator]` | 写在实现了 `GlobalAlloc` 的 static 上，替换全局分配器（同 Rust） |
| `#[link(name = "...", kind = "...")]` | `extern` 块的函数来自哪个动态库（见 1.16） |
| `#[export_name = "..."]`、`#[no_mangle]` | 导出的符号名 |
| `#[link_name = "..."]` | `extern "C"` 函数在链接时使用的符号名（同 Rust） |
| `#[intrinsic]` | 声明由编译器实现的函数（没有函数体），只有 std 能用 |
| `#[deprecated]`、`#[allow(...)]`、`#[warn(...)]`、`#[deny(...)]`、`#[must_use]` | 诊断 |

## 1.16 unsafe 与 FFI

- `unsafe fn`、`unsafe { }`、`unsafe impl`、`unsafe trait`（同 Rust）；`unsafe fn` 的函数体里调用别的 unsafe 操作也要写 `unsafe { }`（同 Rust 2024）
- unsafe 操作：解引用原始指针、调用 unsafe 函数、读写 `static mut`、读 `union` 的字段、实现 unsafe trait
- 原始指针 `*const T` / `*mut T`：方法同 Rust（`add`、`offset`、`read`、`write`、`copy_to`、`as_ref`……）；`std::ptr`、`std::mem`（`MaybeUninit`、`ManuallyDrop`、`transmute`、`size_of`、`align_of`）
- `extern "C"` 的函数按各平台的 C ABI 调用；传给 C 的参数只能是基本类型、原始指针、`#[repr(C)]` 结构体和联合、`Option<&T>`、`Option<extern "C" fn>`
- **只链接动态库，不链接外来的目标代码**（静态库、C 编译器产出的目标文件都不支持，`kind = "static"` 报错）。所以 navi 不需要 C 编译器和系统链接器，自研链接器从任何平台生成任何平台的可执行文件（同 Go 不用 cgo 时）：
  - `extern` 块不写 `#[link]` 时，函数来自系统的 C 库：macOS 的 libSystem，Linux 的 libc、libm、libpthread，Windows 首字母大写的来自 kernel32.dll、其余来自 ucrtbase.dll
  - `#[link(name = "z")]`（`kind` 默认 `"dylib"`）：链接器只记下"这个块的函数来自这个库"，生成导入，不需要库文件本身（同 Rust 的 `kind = "raw-dylib"`）。名字到文件：macOS 是 `/usr/lib/libz.dylib`，Linux 是 `libz.so`，Windows 是 `z.dll`；`name` 里写了路径、`.so` 或 `.dll` 时原样使用
  - `#[link(name = "CoreFoundation", kind = "framework")]`：macOS 的 framework
  - `--linker cc` 改用系统链接器时，这些库作为 `-l`、`-framework` 传给它
- C 函数在当前线程上直接调用（没有运行时，不切换栈）；C 可以回调 navi 写的 `extern "C" fn`，回调里能做任何事；panic 不能穿过 C 的栈帧，到那里进程中止
- 调用 C 函数时，传给它的指针所指的值由程序员保证在 C 使用期间有效（同 Rust）

## 1.17 和 Rust 的差异汇总

语义（所有权、借用、生命周期、trait、泛型、async、unsafe）同 Rust。不同的只有：

| 方面 | Rust | navi |
|---|---|---|
| 宏 | `macro_rules!`、函数式/属性/派生过程宏、`println!` 等 | 没有 `macro_rules!` 和函数式宏；有派生宏和属性宏；打印、断言、panic 是普通函数（1.14） |
| 格式化 | `format!("{x}")` | 模板字符串 `` `${x}` ``（1.13） |
| 构建模式 | debug / release | 只有一种；整数溢出总是检查（1.2） |
| 链接 | 静态库、目标文件、动态库 | 只链接动态库，自己的链接器（1.16） |
| std | 不带执行器；没有 http 等 | 带最小的异步执行器和异步 IO（1.11）；Go 标准库那样的模块（1.14） |
| crate | `core`、`alloc`、`std` | 只有 `std` |
| 编译器特性 | GAT、特化（不稳定） | GAT 以后再做；不做特化 |

## 1.18 完整示例

```rust
// src/main.navi
mod lexer;

use std::{sync::mpsc, thread};
use crate::lexer::{lex, Token};

fn main() {
    let src = "let x = 42 + y1".to_string();
    let (tx, rx) = mpsc::sync_channel::<Vec<Token>>(1);
    thread::spawn(move || {
        tx.send(lex(&src)).unwrap();
    });

    let tokens = rx.recv().unwrap();
    let idents: Vec<&str> = tokens
        .iter()
        .filter_map(|t| match t {
            Token::Ident(name) => Some(name.as_str()),
            _ => None,
        })
        .collect();
    println(`${tokens.len()} tokens, identifiers: ${idents:?}`);
}
```

```rust
// src/lexer.navi
#[derive(Debug, Clone, PartialEq)]
pub enum Token { Ident(String), Num(i64), Sym(char) }

pub fn lex(src: &str) -> Vec<Token> {
    let mut out = Vec::new();
    let mut chars = src.chars().peekable();
    while let Some(&c) = chars.peek() {
        match c {
            ' ' | '\n' => { chars.next(); }
            '0'..='9' => {
                let mut n = 0i64;
                while let Some(&d @ '0'..='9') = chars.peek() {
                    n = n * 10 + (d as i64 - '0' as i64);
                    chars.next();
                }
                out.push(Token::Num(n));
            }
            c if c.is_alphabetic() => {
                let mut s = String::new();
                while let Some(&a) = chars.peek() {
                    if !a.is_alphanumeric() { break; }
                    s.push(a);
                    chars.next();
                }
                out.push(Token::Ident(s));
            }
            _ => { out.push(Token::Sym(c)); chars.next(); }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn lex_num() { assert_eq(lex("42"), Vec::from([Token::Num(42)])); }
}
```
