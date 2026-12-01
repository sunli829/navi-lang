// An ES module the library imports (#[wasm_import(module = "./util.js")]).
export class Box {
  constructor(v) {
    this.v = v;
  }
  twice() {
    return this.v * 2;
  }
}

export function shout(s) {
  return s.toUpperCase() + "!";
}

export function later(x) {
  return new Promise((resolve) => setTimeout(() => resolve(x + 1), 10));
}
