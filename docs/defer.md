# 按块生效的 defer、不分配的 defer、Go 式的锁

navi 没有 RAII（没有 move，值可以随意拷贝，`&T` 是可以随意保存的 GC 指针），资源释放靠 `defer`。这份设计做三件事：

1. `defer` 改成在所在的块结束时执行（同 Swift、Zig），不再等到函数结束（Go）。
2. `defer` 不再分配内存，有 `defer` 的函数也能内联，std 不再因为开销回避它。
3. 锁改成 Go 式：`Mutex`、`RwLock` 不带数据，只负责加锁和解锁，配合 `defer` 使用。

## 1. 语义

### 1.1 规则

- `defer` 在它所在的块结束时执行。离开块的所有方式都算：正常走到块尾、`return`、`break`、`continue`、`?`、panic 展开。
- 块指函数体、`{ ... }`、`if`/`else` 的分支、`match` 的分支、`loop`/`while`/`for` 的循环体、闭包体。
- 同一个块里的多个 `defer` 按相反的顺序执行；离开多层块时，先执行内层的。
- `defer x.f(args)`：接收者和参数在执行到 `defer` 语句时求值（同现在、同 Go）。
- `defer { ... }`：块里的代码在执行时才求值，看到的是变量当时的值（同现在）。
- 循环体里的 `defer` 在每一轮结束时执行，不会在函数里累积。

```rust
fn get(&self, key: &str) -> Value {
    {
        self.mu.lock();
        defer self.mu.unlock();          // 下面的 } 处解锁
        if let Some(v) = self.cache.get(key) {
            return v.clone();            // 先解锁再返回
        }
    }
    let v = load(key);                   // 不持锁
    self.mu.lock();
    defer self.mu.unlock();              // 函数结束时解锁
    self.cache.insert(key.to_string(), v.clone());
    v
}
```

### 1.2 和现在相比

只有写在内层块里的 `defer` 行为会变：以前等到函数结束，现在在内层块结束时执行。仓库里所有的 `defer`（约 20 处，全部在 tests、`lib/std/src/fmt/rt.navi`）都写在函数体最外层，行为不变。

需要改的规格：`spec/language.md` 1.8（“`defer` 绑定在函数上（同 Go），不是绑定在块上”）、1.12（panic 时执行 defer）、1.17 的差异表；`spec/std-diff.md` 加一行说明与 Go 的差别；`docs/plan.md` 中的同一段。

## 2. 现在的开销

- 每个 `defer` 在堆上分配一条记录 `[next, code, ctx, argsize, retsize, loc, args...]`，挂到帧里固定位置（FP-32）的链表上；函数返回时由 `_navi_rundefers` 逐条执行，panic 时由 `rt::native::unwind` 沿帧链执行。
- 有 `defer` 的函数不能内联（`mir/inline.navi`）。
- `defer { ... }` 被编译成闭包，它用到的变量全部装箱到堆上。
- 结果是 std 几乎不用 `defer`（只有 1 处），而是在每个分支手写 `unlock()`/`close()`。例如 `http/h2/client.navi` 的 `on_headers` 里一次 `lock()` 对应 11 个 `unlock()`；持锁时 panic 会让锁一直不放。

## 3. 实现

按块生效以后，任一时刻有哪些 `defer` 在等待执行是静态可知的：每个 `defer` 语句同一时刻最多只有一个实例在等待（循环里的每轮结束就执行了）。因此可以像 Go 1.13/1.14 那样，把记录放在帧里、在出口处直接调用。

### D1：块作用域和栈上的记录

- **MIR 构造**：`Builder` 加一个块作用域栈。`defer` 登记到当前块；在每个离开块的边上（块尾、跳出外层循环的 `break`/`continue`、`return`、`?`）按“内层先、同层逆序”生成被推迟的调用。参数在 `defer` 语句处求值，存进隐藏的局部变量。
- **记录**：每个 `defer` 语句在帧里有一个固定的槽，存 `[next, code, ctx, args...]`。执行到 `defer` 时把槽链到 FP-32 的链表头（两次写，不分配）；正常离开块时直接调用，并把它从链表头摘下（一次写）。
- **panic**：`rt::native::unwind` 不变，仍沿帧链执行链表上剩下的记录，也就是 panic 时还没执行的 `defer`。
- **栈移动**：链表的指针指向栈内，栈增长或收缩复制栈时，要和帧里其他指向栈的指针一起调整（同 Go 的 `adjustdefers`）。
- **wasm**：展开靠返回码，函数在 panic 的返回路径上执行自己链表上的记录，记录同样放在栈上（线性内存里的影子栈）。

这一步完成后，每个 `defer` 的开销是几次寄存器/内存写加一次直接调用，没有 GC 分配。

### D2：`defer { ... }` 不装箱

`defer { ... }` 的闭包只活在本帧，不会逃逸：在逃逸分析里把它标成不逃逸，环境放在 D1 的槽里，用到的变量留在栈上（地址被取用，但不上堆）。正常出口处直接展开块的代码，不经闭包。

### D3：有 defer 的函数可以内联

内联后，被内联函数的作用域成为调用处的一个内层块，它的 `defer` 槽成为调用者帧里的槽，链到调用者的链表上。去掉 `mir/inline.navi` 里对 `has_defer` 的限制。

## 4. Go 式的锁

### 4.1 API

| 类型 | 方法 | 对应 Go |
|---|---|---|
| `Mutex` | `new()`、`lock()`、`unlock()`、`try_lock() -> bool` | `sync.Mutex` |
| `RwLock` | `new()`、`lock()`、`unlock()`、`read_lock()`、`read_unlock()`、`try_lock()`、`try_read_lock()` | `sync.RWMutex` |
| `Condvar` | `new()`、`wait(&Mutex)`、`wait_timeout(&Mutex, Duration)`、`wait_while(&Mutex, F: FnMut() -> bool)`、`notify_one()`、`notify_all()` | `sync.Cond` |

- 类型名和路径保持 Rust 的（`std::sync::Mutex` 等），语义同 Go：不带类型参数，不保护任何数据，加锁和解锁由调用者配对。
- 去掉 `Mutex<T>` 的 `with_lock`、`get_mut`、`into_inner`，`RwLock<T>` 的 `read`/`write` 返回数据的形式、`with_read`/`with_write`。
- 不变：`OnceLock`、`LazyLock`、`Barrier`、`Once`（初始化一次或同步点，不涉及配对的加锁解锁）；`StdoutLock`/`StderrLock`（只是转发，不持锁）。

用法：锁和它保护的数据并排放在结构体里。

```rust
struct Cache {
    mu: Mutex,
    items: HashMap<String, Value>,
}

impl Cache {
    fn put(&self, k: String, v: Value) {
        self.mu.lock();
        defer self.mu.unlock();
        self.items.insert(k, v);
    }
}
```

### 4.2 迁移

- std：约 51 处 `lock()`、85 处 `unlock()`，集中在 `http/h2`、`sync/prims`、`tls`、`http/client`、`regex`、`unique`；改用 `defer` 后，多数函数里重复的 `unlock()` 会消失。
- 编译器：约 9 处；测试：约 19 处。
- 规格：`spec/language.md` 1.14 第 5 条、`spec/std-diff.md` 第 3 节的锁那一行、`sync` 模块文档。

## 5. 步骤

1. D1：块作用域、栈上的记录，规格改成按块生效。验证：现有的 defer 和 panic 测试（`tests/run/unwind.navi`、`control.navi`、`catch.navi`、`panics.navi`、`lowlevel.navi`）不变；新增按块、循环、`break`/`continue`/`?`、嵌套块、栈移动下的测试。
2. L1：锁改成 Go 式，std、编译器、测试一起迁移，std 里手写多处 `unlock()` 的地方改用 `defer`。
3. D2：`defer { ... }` 不装箱。
4. D3：有 `defer` 的函数可以内联。

每一步单独验证、单独提交。

在下一个 release 成为自举用的版本之前，std 和编译器只在函数体的最外层写 `defer`：stage1 由上一个 release 构建，它的 `defer` 仍在函数结束时执行，写在内层块里的会推迟释放（循环里还可能死锁）；最外层的两种语义相同。

## 6. 进度

| 步骤 | 状态 |
|---|---|
| D1 按块生效 | 完成：MIR 的 `PopDefer`（块尾、`break`、`continue` 处取下最后一条记录再执行），`tests/run/defer_blocks.navi` |
| D1 栈上的记录 | 完成：记录放在帧里的槽，指针字在栈图里（2026-12-04 起按调用点的活性，链上的记录是栈对象：docs/stalewords.md）；一个 `defer` 的额外开销 13 ns → 4 ns（`_navi_rundefers` 的间接调用占大半，可在正常出口直接调用），`tests/run/defer_records.navi` |
| L1 Go 式的锁 | 完成：`Mutex`、`RwLock`、`Condvar` 同 Go；std（env、tls、http、h2、regex、rand、log、unique、fmt）、编译器、测试迁移，`h2::client::on_headers` 的 11 个 `unlock()` 合成一个 `defer`；共享的锁和数据放进堆上的结构体（`http::client`、`regex` 的 `Pool`，克隆共享） |
| D2 `defer { .. }` 不装箱 | 完成，按 docs/closures.md 的 C2、C3：`defer { .. }` 的闭包不逃逸，环境和用到的变量留在帧里；含它的（非泛型）函数可以内联。正常出口处仍经闭包调用块的代码（没有直接展开） |
| D3 有 defer 的函数可以内联 | 完成：被内联函数的 defer 成为调用者帧里的记录；它的每个 `return` 处按那里仍登记的 defer 数插入 `PopDefer`（`mir/inline.navi` 的 `defer_depths`）；`tests/run/defer_inline.navi`。`defer { .. }` 仍是闭包，含它的函数仍不内联（D2） |
