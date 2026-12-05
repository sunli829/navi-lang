# 运行时的帧也按栈图精确扫描（设计）

docs/stackmaps.md 之后剩下的保守扫描：`std::rt` 的帧（栈图带 MAP_RUNTIME）整帧保守扫描，理由是"运行时的整数可能装着某个对象唯一的地址"。代价：帧里没写过的槽、死了的槽留着旧值，长时间活着的运行时帧会留住已死的对象。`collections_release` 在 `NAVI_DEBUG=gcminheap` 下偶发失败（200 次约 1～5 次），就是被 `std::rt::testing::run_tests`、`sched::park_on_few` 的帧里的旧值留住了 HashMap 的旧条目数组。用户 2026-12-03 定：同 Go，运行时的帧也精确扫描。

## Go 的做法

- 运行时和别的代码一样有栈图，GC 只看活着的指针槽；`uintptr` 不是根。
- 规则：堆对象的地址不能只放在 `uintptr` 里跨过可能停下的点（调用）；需要时用 `unsafe.Pointer`，或者在系统栈上做（系统栈不扫描），或者禁止抢占。
- 栈移动同样只看栈图（运行时也是）。

## 现状

- 栈移动已经按 Go 的规则：运行时的帧按栈图移动，整数里的栈地址不调整（`sched::move_frames`）。运行时代码大体已经守这条规则。
- GC 只在这些地方扫描一个 G 的运行时帧：序言处为停世界或标记器的要求停下（运行时代码不会因时间片被抢占）、阻塞操作里切走、阻塞在 C 调用里、分配时扫自己的栈（协助、周期开始）。收集器自己的标记、清扫大多在系统栈上（不扫描）。
- `std::rt` 约 1.6 万行，`as usize` 约 470 处（sched 232、gc 137、native 25……），大部分是 C 内存（span、标记栈、表）、栈地址和计算，不是堆对象。

## 设计

1. **默认精确**：MAP_RUNTIME 的帧和其他帧一样，按调用点的位图扫描，保存的寄存器按调用掩码（`sched::scan_frames` 去掉"整帧"分支，`scan_but_saved` 不再需要）。没有栈图的代码（手写的汇编例程）照旧整帧扫描。
2. **例外**：确实要保守扫描的运行时函数标 `#[conservative_frame]`（编译器给它的栈图置新的 MAP_WHOLE："整帧扫描"；MAP_RUNTIME 仍表示运行时的代码，时间片不在那里抢占。v0.0.12 不认识这个属性，所以要下一个 release 之后 std 里才能用）。目标是没有或极少。
3. **审查**：逐个看 `std::rt` 里跑在 G 的栈上、会调用别的函数的代码，找"堆对象的地址只在整数里跨过调用"的地方，改成指针类型（`*mut T` / `&T` 在栈图里是指针）或在系统栈上做。重点：sched（G、通道、等待队列、select）、native（分配入口、复制）、netpoll、signal、testing。
4. **校验**：
   - 新的压力组合：`gcminheap` + `gcpoison`（释放的对象填毒值）+ `clobberdead` + `gcroot`，跑 tests/run、单独编 std 的快速循环（`-d keeptemps`）、自编译循环；
   - 一个调试开关 `NAVI_DEBUG=rtwhole` 恢复运行时帧整帧扫描，出问题时用来二分。
   - `gcroot` 同样检查运行时帧（精确之后它们不再有"整帧"豁免）。
5. **收尾**：`collections_release` 收紧（去掉为保守扫描留的余量），docs/stackmaps.md、docs/runtime.md、refactor.md B7 更新。

## 规则：std 里指针不变成没标明的整数（用户 2026-12-03 定）

- 问题：精确扫描只认指针类型的槽，一个只被整数（`usize`）引用的对象会被回收；整数里的栈地址在栈移动时也不会调整。以前运行时的帧整帧保守扫描，碰巧把这类整数当地址，掩盖了问题。
- 规则（编译器在类型检查 `as` 时强制，std 里是错误）：原始指针转成整数只能经过 `std::ptr::untraced(p)`，它说明这个地址不是对象的（C 内存、栈、static、只当数字用：打印、比较、身份）；对对象的地址做运算就保持指针（`p.add(n)`、`p.byte_add(n)`）。这样 std 里任何整数都不会悄悄装着对象的地址：参数、字段、static、返回值的路径都堵住了，每个例外都在源码里写明，可以 grep 审查。仍然要靠写代码的人判断 `untraced` 用得对不对。
- `untraced` 是内建函数（2026-12-05，v0.0.13 之后）：后端就地把指针当整数用，std 里没有一处 `as` 把指针转成整数。v0.0.14 之前自举用的编译器不认识它，那时 std 里有个过渡函数 `std::rt::native::untraced`（把指针的字按整数读出，不经过 `as`）；`tools/bootstrap-version` 换成 v0.0.14 后已删掉。编译器 17.835 MB（17.852）。
- 用户的代码同 Go：不检查，spec 写明"指针转成的整数不引用对象"（同 Go 的 `uintptr` 规则）。
- 先前试过的两种（都弃用）：寄存器分配后报告"由指针转来的整数活着跨过调用"（只是报告）；MIR 上按活性检查加函数级 `#[allow]`（只看函数内部，参数、字段、返回值都漏掉，函数级豁免太粗）。
- 查出并改掉的真问题：`sched::add_timer`、`netpoll::reg_add` 新分配的数组在复制期间只在整数里；Windows 的 IO 操作记录（`netpoll::op_new`，内核在 IO 完成前写它）和 `ReadFile`/`WriteFile` 的 `OVERLAPPED` 在 std 里以整数传递，std 的帧精确扫描以来就可能被收走。
- 同样的问题（第二轮，`-d checkstd` 查出泛型函数里的）：`gc::Weak::new`、`gc::add_cleanup`、通道的接收端登记把对象的地址以整数传进运行时，运行时在可能停下的地方（分配、`start_helpers`、函数序言）之后才登记，调用方若此后不再用这个对象，它可能先被收走；`weak_handle` 新分配的句柄也只在整数里跨过 `special_lock` 的序言（序言可以为停世界停下，`preempt_off` 之后才不会）；`Vec` 腾空槽位的 `clear_removed` 同理（腾空的若是刚被收走、又分配给别人的缓冲区，就清了别人的数据）；`Weak::upgrade` 的句柄。现在都以指针传进去，在 `preempt_off` 之后才变成整数。
- 地址以整数放在交给内核或 C 的内存里（Windows 的 `WSABUF`、CryptoAPI 的参数结构）：缓冲区要活到操作结束，调用后 `std::hint::black_box` 用一次（同 Go 的 `runtime.KeepAlive`）。Windows 的直接读写、`x509` 的链验证原先没有保证。
- 第三轮（2026-12-04，tests/run/c_callback 的 `callbacks_allocate_while_a_collection_marks` 在 gcminheap 下偶发失败，精确扫描后从约 1/8 升到约 3/4）：分配器的慢路径（`gc::alloc_mt`，小对象和大对象）拿到对象后，地址是 `take_owned` / `alloc_large` 返回的整数，`preempt_on` 之后才调用 `set_info` 记它的指针字；`set_info` 的序言可以为停世界停下，一轮收集在这时开始，这个白对象只在整数里，被收走（刚分配的 `Vec` 头部等）。现在同 Go 的 `mallocgc`：`set_info` 放在 `preempt_off` 之内，对象变成指针之后才 `preempt_on`。修后 gcminheap 160 次、gcminheap,rtwhole 和 gcminheap,clobberdead 各 80 次都不失败（修前 40 次失败 29 次）。是用 `NAVI_DEBUG=rtwhole=名字`（只整帧扫描名字含它的运行时函数）缩小范围时想到的；整帧扫描时也偶尔失败（修前 40 次失败 7 次），修后同样不再失败。
- 同一天（tests/run/crypto_x509 在 gcminheap,clobberdead 下约 1/10 崩在 `x509::hostname_error`，读到已回收的证书）：MIR 在可能阻塞的 C 调用前调用的是 `sched::enter_c`，它再调用 `enter_blocked`；3f95e0f 之后 `enter_blocked` 记下的是调用它的帧，也就是 `enter_c` 的，可 `enter_c` 在 C 调用开始前就返回了，收集器按一个已经不存在的帧扫描阻塞的 G（之后 `exit_blocked` 的帧就压在那里），调用方放在被调用方保存寄存器里的值（`c`）可能读错。以前 `platform_verify_in` 的 `all`（也存着 `c`）一直算活的，掩盖了它；栈对象之后它死得早了，问题才出来（`NAVI_DEBUG=stackobjwhole=platform_verify_in` 也不再失败，由此找到）。现在同 Go 的 `cgocall` 调用 `entersyscall`：MIR 先调用 `prepare_c`（M 的回调 G），再在做 C 调用的函数里直接调用 `enter_blocked`；`enter_c` 只留给 v0.0.12 自举时用。修后 100 次不失败（修前 9～11 次）。没能写出在修前稳定失败的单独测试，由 crypto_x509 的这个组合覆盖。
- 规则的边界：`untraced` 的整数只在不会停下的地方（`preempt_off` 之内，或之后不再有调用）表示对象的地址；跨过可能停下的点，对象要另有指针引用它。

## 分步

1. （2026-12-03 完成）开关和机制：`#[conservative_frame]`、`NAVI_DEBUG=rtwhole`，扫描默认精确（暂时默认 rtwhole 开，行为不变），`gcroot` 覆盖运行时帧。
2. （2026-12-03 完成）审查并按"规则"改写 std（约 410 处指针转整数）；在压力组合下关掉 rtwhole 跑到稳定。编译器 17.79 MB（之前 17.61）：多出来的几乎都是内联的 `untraced`、`is_null`、`byte_add` 在内联树和行表里的记录（`__text` 只多 7 KB），改成内建函数后会消失。
3. （2026-12-03 完成）默认精确，收紧 `collections_release`，量（保留测试、编译器速度），文档。`collections_release` 偶发失败的原因就是运行时整帧扫描的帧里的旧值：整帧扫描时 gcminheap 下 150 次里有几次 5 轮收集都收不掉，精确后至多第一轮之后还活着、下一轮收掉（第一轮还活着的原因未查明，扫描前就有）；测试改成移走、清空的值 0 个活着，map 至多留下的 10 个，gcminheap、clobberdead、gcpoison 下各 100 次全过。保留测试 20 个对象留下 3～4 个（整帧扫描 6 个）。编 std 加 hello 1.85 s（之前 1.84 s，各 8 次，在误差内）。

待定（另做）：传给 C 函数的指针参数在调用期间没有保证活着。参数在寄存器里，调用后不再用的话，调用方的栈图不把它算活的；G 阻塞在 C 里时收集器照常运行，参数指向的对象可能被收走（std 之前整帧保守扫描时也只是碰巧没出事）。Go 的规则：传给 C 的 Go 指针在调用期间保持活着（cgo 生成的代码在调用后 `_Cgo_use`，`syscall` 的 `uintptr` 参数由编译器保活）。做法：编译器把 `extern "C"` 调用的指针参数当作调用后还要读（在调用处活着）。
