// Calls the exports of the module navi build made of this library
// (tools/wasm_test.sh runs it with navi wasm-page): results, conversions
// and errors. Its output goes to __out, its status to __exit.
import init, * as m from "./export_lib.js";

const log = (s) => __out(1, String(s) + "\n");

function eq(got, want, what) {
  const g = JSON.stringify(got);
  const w = JSON.stringify(want);
  if (g !== w) throw new Error(`${what}: got ${g}, want ${w}`);
}

function throws(f, type, msg, what) {
  try {
    f();
  } catch (e) {
    if (!(e instanceof type)) throw new Error(`${what}: threw ${e}, not a ${type.name}`);
    if (!String(e.message).includes(msg)) throw new Error(`${what}: threw ${JSON.stringify(e.message)}`);
    return;
  }
  throw new Error(`${what}: did not throw`);
}

try {
  throws(() => m.greet("early"), Error, "call init() first", "before init");
  await init();
  await init();
  eq(m.started(), 42, "the start function ran");
  eq(m.greet("navi"), "hello, navi", "greet");
  eq(m.add(2, 0.5), 2.5, "add");
  eq(m.sum([1, 2, 3.5]), 6.5, "sum");
  eq(m.sum(new Float64Array([1, 2])), 3, "sum of a typed array");
  const r = m.reversed(new Uint8Array([1, 2, 3]));
  eq(r instanceof Uint8Array, true, "bytes come back as a Uint8Array");
  eq(Array.from(r), [3, 2, 1], "reversed");
  eq(Array.from(m.reversed([7, 8])), [8, 7], "reversed from an array");
  eq(m.words("a b  c"), ["a", "b", "c"], "words");
  eq(m.first_char("héllo"), "h", "first_char");
  eq(m.first_char(""), undefined, "first_char of nothing");
  eq(m.half(10), 5, "half");
  throws(() => m.half(3), Error, "3 is odd", "an Err throws");
  eq(m.countKeys({ a: 1, b: 2 }), 2, "js_name");
  eq(m.default_or(undefined), -1, "None from undefined");
  eq(m.default_or(null), -1, "None from null");
  eq(m.default_or(7), 7, "Some");
  eq(m.type_name("s"), "String", "a Value as it is");
  eq(m.nothing(), undefined, "()");
  throws(() => m.add("x", 1), TypeError, "a: expected a number, got a string", "a wrong type");
  throws(() => m.add(1.5, 1), TypeError, "a: expected an integer", "not an integer");
  throws(() => m.add(2 ** 40, 1), TypeError, "a: 1099511627776 is out of range", "out of range");
  throws(() => m.sum("x"), TypeError, "xs: expected an array", "not an array");
  throws(() => m.countKeys([1]), TypeError, "m: expected an object", "not an object");
  eq(m.moved({ x: 1, y: 2, label: "a", tags: ["t"] }, 0.5), { label: "a", tags: ["t"], x: 1.5, y: 2 }, "serde in and out");
  eq(m.moved({ x: 1, y: 2, tags: [] }, 1), { label: null, tags: [], x: 2, y: 2 }, "a missing Option");
  eq(m.line(2), [{ label: null, tags: [], x: 0, y: 0 }, { label: null, tags: [], x: 1, y: 0 }], "a Vec of serde data");
  throws(() => m.moved({ x: "no" }, 1), TypeError, "p:", "serde's error names the parameter");
  log("ok");
  __exit(0);
} catch (e) {
  __out(2, `${e}\n${e.stack || ""}\n`);
  __exit(1);
}
