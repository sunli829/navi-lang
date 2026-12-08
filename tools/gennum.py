#!/usr/bin/env python3
"""Generates lib/std/src/num.navi and lib/std/src/num/ext.navi, the
integer and float types' inherent methods and the conversions between them,
and lib/std/src/sync/atomic.navi, the atomic integers (Rust writes these
with macros), from the templates in tools/gennum/; and lib/std2's num.navi
and num/ext.navi from the same templates (OWN true).

Usage:
  tools/gennum.py           writes the files
  tools/gennum.py --check   fails if they differ from what it would write
  tools/gennum.py --stdout FILE [--own]   prints one (num.navi, ext.navi or
                            atomic.navi; --own: lib/std2's)

A template is navi source with these additions:

  - A line whose first non-blank character is % is a line of Python: a
    statement ending in ':' (for, if, elif, else, while) opens a block,
    `%end` closes it, others are statements. `%load(t)` sets the names
    below for type t; `%include("file")` puts tools/gennum/file there.
  - In other lines $name and $(expression) are replaced by the value of a
    Python name or expression (str() of it; ${ is navi's own, left alone).
  - `%# text` is a comment.

OWN is whether the file is lib/std2's (ownership semantics). The names for
an integer type t (see Ty): T (t), U and S (the unsigned and
signed type of its width), BITS, NBYTES, MIN, MAX (Python ints), signed,
size (isize or usize), wide (128 bits); for a float: T, U and S (the
integer types of its bits), BITS, NBYTES, F64 (f64 or not).

The docs of the number types' public methods and constants are not in the
templates (atomic.navi's are): tools/numdocs.py writes them (as Rust's, with an example for
each type) above each `pub fn` and `pub const` of an `impl <type>` block,
and above the items it lists in OTHER.

The output is as navi fmt leaves it (tools/test.sh checks std with
`navi fmt --check` too): write the templates formatted. A blank line before
a closing brace or after another is dropped, so the items of a %for loop
can each end with one; an if-else written on one line is broken over five
when navi fmt would (longer than 50 columns), so a template can write one
line for every type.
"""
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import numdocs  # noqa: E402

ROOT = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
TEMPLATES = os.path.join(ROOT, "tools", "gennum")
# (template, file, OWN: for lib/std2, ownership semantics' std.)
FILES = [
    ("num.navi", "lib/std/src/num.navi", False),
    ("ext.navi", "lib/std/src/num/ext.navi", False),
    ("atomic.navi", "lib/std/src/sync/atomic.navi", False),
    ("num.navi", "lib/std2/src/num.navi", True),
    ("ext.navi", "lib/std2/src/num/ext.navi", True),
    ("atomic_own.navi", "lib/std2/src/sync/atomic.navi", True),
]

SIGNED = ["i8", "i16", "i32", "i64", "isize"]
UNSIGNED = ["u8", "u16", "u32", "u64", "usize"]
SMALL = SIGNED + UNSIGNED
# The order of the types' blocks in the files.
INTS = SMALL + ["u128", "i128"]
FLOATS = ["f64", "f32"]
BITS = {"i8": 8, "i16": 16, "i32": 32, "i64": 64, "isize": 64, "i128": 128,
        "u8": 8, "u16": 16, "u32": 32, "u64": 64, "usize": 64, "u128": 128}


class Ty:
    """What a template knows about a type."""

    def __init__(self, t):
        self.T = t
        if t in FLOATS:
            self.BITS = 32 if t == "f32" else 64
            self.NBYTES = self.BITS // 8
            self.U = "u32" if t == "f32" else "u64"
            self.S = "i32" if t == "f32" else "i64"
            self.F64 = t == "f64"
            return
        self.BITS = BITS[t]
        self.NBYTES = self.BITS // 8
        self.signed = t[0] == "i"
        self.U = "u" + t[1:]
        self.S = "i" + t[1:]
        self.size = t in ("isize", "usize")
        self.wide = self.BITS == 128
        if self.signed:
            self.MIN = -(1 << (self.BITS - 1))
            self.MAX = (1 << (self.BITS - 1)) - 1
        else:
            self.MIN = 0
            self.MAX = (1 << self.BITS) - 1


def from_kind(f, t):
    """How t converts from the integer type f, as Rust's core::convert::num:
    'from' (lossless on every target: From, and TryFrom with Infallible), or
    the condition under which TryFrom fails (a navi expression of value)."""
    a, b = Ty(f), Ty(t)
    if not a.size and not b.size and a.BITS < b.BITS and (a.signed <= b.signed):
        return "from"
    if (f, t) in (("i8", "isize"), ("i16", "isize"), ("u8", "isize"), ("u8", "usize"), ("u16", "usize")):
        return "from"
    if f == "u128":
        return f"value > {t}::MAX as u128"
    if f == "i128":
        if t == "u128":
            return "value < 0"
        if b.signed:
            return f"value < {t}::MIN as i128 || value > {t}::MAX as i128"
        return f"value < 0 || value > {t}::MAX as i128"
    if t == "u128":
        return "value < 0" if a.signed else "false"
    if t == "i128":
        return "false"
    if a.signed and not b.signed:
        return f"value < 0 || value as u64 > {t}::MAX as u64"
    if a.signed:
        return f"(value as i64) < {t}::MIN as i64 || value as i64 > {t}::MAX as i64"
    return f"value as u64 > {t}::MAX as u64"


# --- Templates ---------------------------------------------------------------

SUBST = re.compile(r"\$(?:([A-Za-z_]\w*)|\()")


def subst_parts(line):
    """line split into ('s', text) and ('e', python expression) parts."""
    parts = []
    i = 0
    while True:
        m = SUBST.search(line, i)
        if not m:
            break
        parts.append(("s", line[i:m.start()]))
        if m.group(1):
            parts.append(("e", m.group(1)))
            i = m.end()
            continue
        depth = 1
        j = m.end()
        while depth:
            if j == len(line):
                raise SyntaxError(f"unclosed $( in {line!r}")
            depth += {"(": 1, ")": -1}.get(line[j], 0)
            j += 1
        parts.append(("e", line[m.end():j - 1]))
        i = j
    parts.append(("s", line[i:]))
    return [p for p in parts if p != ("s", "")]


def compile_template(text, name):
    """The template as Python source."""
    out = []
    depth = 0
    for n, line in enumerate(text.split("\n"), 1):
        s = line.lstrip()
        ind = "    " * depth
        if s.startswith("%"):
            stmt = s[1:].strip()
            if stmt.startswith("#"):
                continue
            if stmt == "end":
                depth -= 1
                if depth < 0:
                    raise SyntaxError(f"{name}:{n}: %end without a block")
            elif re.match(r"(elif\b|else\b)", stmt):
                out.append("    " * (depth - 1) + stmt)
            elif stmt.endswith(":"):
                out.append(ind + stmt)
                depth += 1
            else:
                out.append(ind + stmt)
            continue
        parts = subst_parts(line)
        expr = " + ".join(repr(v) if k == "s" else f"str({v})" for k, v in parts) or "''"
        out.append(f"{ind}_emit({expr})  # {name}:{n}")
    if depth != 0:
        raise SyntaxError(f"{name}: a block without %end")
    return "\n".join(out)


# An if-else on one line (arms without braces).
IF_ELSE = re.compile(r"^( *)if ([^{}]+) \{ ([^{}]+) \} else \{ ([^{}]+) \}$")


def if_else(line):
    """line, or if it is an if-else on one line longer than navi fmt keeps
    on one (rustfmt's single_line_if_else_max_width, 50), that on five."""
    m = IF_ELSE.match(line)
    if not m or len(line) - len(m.group(1)) <= 50:
        return [line]
    ind, cond, a, b = m.groups()
    return [f"{ind}if {cond} {{", f"{ind}    {a}", f"{ind}}} else {{", f"{ind}    {b}", f"{ind}}}"]


def render(name, own=False):
    """The file name (num.navi or ext.navi) from its template (for lib/std2
    if own)."""
    lines = []
    ns = {}

    def load(t):
        for k in vars(Ty(ns["T"])) if "T" in ns else ():
            del ns[k]
        ns.update(vars(Ty(t)))

    def include(file):
        with open(os.path.join(TEMPLATES, file), encoding="utf-8") as f:
            text = f.read()
        if text.endswith("\n"):
            text = text[:-1]
        exec(compile(compile_template(text, file), file, "exec"), ns)

    ns.update(OWN=own, Ty=Ty, SIGNED=SIGNED, UNSIGNED=UNSIGNED, SMALL=SMALL, INTS=INTS, FLOATS=FLOATS,
              from_kind=from_kind, load=load, include=include, _emit=lines.append)
    include(name + ".in")
    # As navi fmt: no blank line after another or before a block's closing
    # brace (so a template can end each item of a loop with one).
    out = []
    for line in lines:
        if out and out[-1] == "" and (line == "" or line.strip() == "}"):
            out.pop()
        out += if_else(line)
    while out and out[-1] == "":
        out.pop()
    text = "\n".join(out)
    # (atomic.navi's docs are in its template.)
    return (text if name.startswith("atomic") else numdocs.document(text)) + "\n"


def main():
    args = sys.argv[1:]
    if args[:1] == ["--stdout"]:
        sys.stdout.write(render(args[1], args[2:] == ["--own"]))
        return
    check = args == ["--check"]
    if args and not check:
        sys.exit(__doc__)
    bad = []
    for name, path, own in FILES:
        want = render(name, own)
        path = os.path.join(ROOT, path)
        have = None
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                have = f.read()
        if have == want:
            continue
        if check:
            bad.append(path)
        else:
            with open(path, "w", encoding="utf-8", newline="\n") as f:
                f.write(want)
            print("wrote", os.path.relpath(path, ROOT))
    if bad:
        for p in bad:
            print(f"{os.path.relpath(p, ROOT)} differs from tools/gennum.py's output "
                  "(edit tools/gennum/*.in and run tools/gennum.py)")
        sys.exit(1)


if __name__ == "__main__":
    main()
