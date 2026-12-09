Programs of ownership semantics (docs/ownership.md), built with lib/std2
(NAVI_STD=lib/std2), as tools/test.sh runs them: in resolve/ (name
resolution) and types/ (type checking) the files of ok/ and sigs/ have no
errors and those of err/ exactly the errors annotated with
"//~ ERROR text", as tests/resolve's and tests/types'; a "// sig: text"
says what an item's signature (with its regions) is.
In mir/, x.navi's MIR (navi mir-dump: moves, drops, the ends of storage;
docs/borrowck.md) is x.out.
In builderr/, x.navi's build fails with the errors in x.out (those found
when the code is made: Send of closures and futures, docs/async.md).
