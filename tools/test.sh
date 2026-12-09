#!/bin/sh
# Runs the tests with a self-hosted navi: tests/run (navi test), tests/ui
# (diagnostics), navi test / bench on tests/harness, fmt, lsp, the front
# end's tests and dependencies.
#
#   tools/test.sh path/to/navi
set -e
navi=${1:?usage: tools/test.sh path/to/navi}
# An absolute path: some tests run it from other directories.
case "$navi" in
/* | ?:*) ;;
*) navi=$(pwd)/$navi ;;
esac
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail=0
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) os=windows ;;
*) os=unix ;;
esac
# Diagnostic annotations, as rustc's ui tests: "//~ ERROR text" (or WARN)
# expects a diagnostic on that line whose message contains text; "//~^"
# is the line above (one ^ a line), "//~|" the previous annotation's line.
# Prints "line<TAB>KIND<TAB>text" lines.
annotations() {
	awk '{
		i = index($0, "//~"); if (i == 0) next
		r = substr($0, i + 3); t = NR
		if (substr(r, 1, 1) == "|") { t = last; r = substr(r, 2) }
		else while (substr(r, 1, 1) == "^") { t--; r = substr(r, 2) }
		last = t
		sub(/^ +/, "", r); k = r; sub(/ .*/, "", k); m = substr(r, length(k) + 1); sub(/^ +/, "", m)
		if (k == "WARNING") k = "WARN"
		print t "\t" k "\t" m
	}' "$1"
}
# The diagnostics of navi's output (path:line:col: [warning: ]message) in
# annotations' format.
diags() {
	awk '{
		if (!match($0, /:[0-9]+:[0-9]+: /)) next
		split(substr($0, RSTART + 1, RLENGTH - 3), at, ":")
		m = substr($0, RSTART + RLENGTH); k = "ERROR"
		if (substr(m, 1, 9) == "warning: ") { k = "WARN"; m = substr(m, 10) }
		if (substr(m, 1, 6) == "note: ") { k = "NOTE"; m = substr(m, 7) }
		print at[1] "\t" k "\t" m
	}'
}
# Matches $tmp/diag.got against $tmp/diag.want (both from annotations'
# format): each diagnostic needs an annotation of its line and kind whose
# text it contains, and each annotation a diagnostic.
match_diags() {
	awk -F'\t' 'FILENAME == ARGV[1] { line[NR] = $1; kind[NR] = $2; text[NR] = $3; n = NR; next }
		{ for (i = 1; i <= n; i++) if (!used[i] && line[i] == $1 && kind[i] == $2 && index($3, text[i]) > 0) { used[i] = 1; next }
		  print "unexpected: " $1 ": " $2 " " $3; bad = 1 }
		END { for (i = 1; i <= n; i++) if (!used[i]) { print "missing: " line[i] ": " kind[i] " " text[i]; bad = 1 } exit bad }' \
		"$tmp/diag.want" "$tmp/diag.got" > "$tmp/diag.diff"
}
# tests/run: files of #[test] functions; navi test runs them (in parallel,
# each file's output printed when it ends), all must pass. A hung test
# fails after 5 minutes. (js-wasm32's std first: tests build for it
# themselves, several processes at once, which navi test does not see;
# docs/build-graph.md.)
printf 'pub fn f() {}\n' > "$tmp/wasm_std.navi"
"$navi" build --target js-wasm32 -o "$tmp/wasm_std.wasm" "$tmp/wasm_std.navi" > /dev/null 2>&1 || true
"$navi" test --timeout 5m tests/run/*.navi || fail=1
# tests/ui: navi build reports exactly the annotated errors and warnings;
# a file without ERROR annotations builds.
for f in tests/ui/*.navi; do
	n=$(basename "$f" .navi)
	set +e
	"$navi" build -o "$tmp/$n" "$f" > "$tmp/$n.build" 2>&1
	code=$?
	set -e
	annotations "$f" > "$tmp/diag.want"
	diags < "$tmp/$n.build" > "$tmp/diag.got"
	if awk -F'\t' '$2 == "ERROR" { e = 1 } END { exit !e }' "$tmp/diag.want"; then want_fail=1; else want_fail=0; fi
	if [ "$want_fail" = 1 ] && [ "$code" = 0 ]; then
		echo "FAIL $f (built)"; fail=1
	elif [ "$want_fail" = 0 ] && [ "$code" != 0 ]; then
		echo "FAIL $f (build)"; cat "$tmp/$n.build"; fail=1
	elif match_diags; then
		echo "ok   $f"
	else
		echo "FAIL $f (diagnostics)"; head -20 "$tmp/diag.diff"; fail=1
	fi
done
# Derive macros (docs/derive.md): tests/derive/macros's, used by app (its
# output) and bad (exactly the annotated errors).
set +e
(cd tests/derive/app && "$navi" build -o "$tmp/derive-app" > "$tmp/derive-app.build" 2>&1) && "$tmp/derive-app" > "$tmp/derive-app.out" 2>&1
code=$?
(cd tests/derive/bad && "$navi" build -o "$tmp/derive-bad" > "$tmp/derive-bad.build" 2>&1)
bad=$?
(cd tests/derive/badjs && "$navi" build --target js-wasm32 -o "$tmp/derive-badjs.wasm" > "$tmp/derive-badjs.build" 2>&1)
badjs=$?
(cd tests/derive/blockjs && "$navi" build --target js-wasm32 -o "$tmp/derive-blockjs.wasm" > "$tmp/derive-blockjs.build" 2>&1)
blockjs=$?
set -e
if [ "$code" = 0 ] && cmp -s "$tmp/derive-app.out" tests/derive/app/expected.out; then
	echo "ok   derive macros (tests/derive/app)"
else
	echo "FAIL derive macros (tests/derive/app)"; cat "$tmp/derive-app.build" "$tmp/derive-app.out"; fail=1
fi
annotations tests/derive/bad/src/main.navi > "$tmp/diag.want"
diags < "$tmp/derive-bad.build" > "$tmp/diag.got"
if [ "$bad" != 0 ] && match_diags; then
	echo "ok   derive macro errors (tests/derive/bad)"
else
	echo "FAIL derive macro errors (tests/derive/bad)"; head -20 "$tmp/diag.diff"; fail=1
fi
annotations tests/derive/badjs/src/lib.navi > "$tmp/diag.want"
diags < "$tmp/derive-badjs.build" > "$tmp/diag.got"
if [ "$badjs" != 0 ] && match_diags; then
	echo "ok   extern \"js\" checks (tests/derive/badjs)"
else
	echo "FAIL extern \"js\" checks (tests/derive/badjs)"; head -20 "$tmp/diag.diff"; fail=1
fi
annotations tests/derive/blockjs/src/lib.navi > "$tmp/diag.want"
diags < "$tmp/derive-blockjs.build" > "$tmp/diag.got"
if [ "$blockjs" != 0 ] && match_diags; then
	echo "ok   blocking exports (tests/derive/blockjs)"
else
	echo "FAIL blocking exports (tests/derive/blockjs)"; head -20 "$tmp/diag.diff"; fail=1
fi
# The assembler (compiler/src/asm) against clang's, where there is one
# that targets both (macOS).
if [ "$(uname -s)" = Darwin ] && command -v clang > /dev/null && command -v objdump > /dev/null && command -v python3 > /dev/null; then
	for arch in arm64 amd64; do
		if python3 tools/asmcheck.py $arch "$navi" tests/asm/$arch.txt "$tmp/asm-$arch" > "$tmp/asm.out" 2>&1; then
			echo "ok   assembler $arch (tests/asm/$arch.txt)"
		else
			echo "FAIL assembler $arch"; head -20 "$tmp/asm.out"; fail=1
		fi
	done
fi
# navi test and navi bench on a crate with passing and failing tests.
set +e
# (Without call stacks: they name threads and full paths; tests/run/traceback
# has them.)
NAVI_TRACEBACK=none "$navi" test tests/harness > "$tmp/harness.out" 2>/dev/null
code=$?
# (A failed test's panic message names its file by its full path.)
got_out=$(grep -v ' panicked at ' "$tmp/harness.out")
set -e
if [ "$got_out" = "$(cat tests/harness/expected.out)" ] && [ "$code" = 1 ]; then
	echo "ok   navi test tests/harness"
else
	echo "FAIL navi test tests/harness (exit $code)"; echo "$got_out"; fail=1
fi
# (With what each iteration allocated, as go test -benchmem: fib nothing,
# a Vec of 16 u64 at least 128 bytes in one or more objects.)
bo=$("$navi" bench tests/harness 2>&1)
if [ "$(echo "$bo" | grep -c ' ns/iter ')" = 3 ] \
	&& echo "$bo" | grep -Eq 'bench_fib .* 0 B/iter +0 allocs/iter' \
	&& echo "$bo" | grep 'bench_alloc ' | awk '{ for (i = 1; i < NF; i++) { if ($(i+1) == "B/iter") b = $i; if ($(i+1) == "allocs/iter") a = $i } } END { exit !(b >= 128 && a >= 1) }'; then
	echo "ok   navi bench tests/harness"
else
	echo "FAIL navi bench tests/harness"; echo "$bo"; fail=1
fi
# std, std2 and the compiler stay formatted (navi fmt, as nightly rustfmt).
for d in lib/std lib/std2 compiler; do
	if "$navi" fmt --check $d > "$tmp/stdfmt.out" 2>&1; then echo "ok   navi fmt --check $d"; else echo "FAIL navi fmt --check $d"; head -20 "$tmp/stdfmt.out"; fail=1; fi
done
# std's per-type integer, float and atomic code (num.navi, num/ext.navi,
# sync/atomic.navi) is what tools/gennum.py makes of its templates in
# tools/gennum/.
if command -v python3 > /dev/null; then
	if python3 tools/gennum.py --check > "$tmp/gennum.out" 2>&1; then echo "ok   generated num and atomic code"; else echo "FAIL generated num and atomic code"; cat "$tmp/gennum.out"; fail=1; fi
fi
# navi fmt on a module's file finds its modules where the compiler does
# (src/a.navi's mod b: src/a/b.navi), and on a directory that is no
# crate's, formats every file in it.
fp=$tmp/fmtp
mkdir -p "$fp/src/a" "$fp/loose/sub"
printf '[package]\nname = "p"\n' > "$fp/navi.toml"
printf 'mod a;\n' > "$fp/src/lib.navi"
printf 'mod b;\n' > "$fp/src/a.navi"
printf 'fn  inner( ) {}\n' > "$fp/src/a/b.navi"
printf 'fn  decoy( ) {}\n' > "$fp/src/b.navi"
printf 'fn  y( ) {}\n' > "$fp/loose/sub/y.navi"
r1=$(cd "$fp" && "$navi" fmt --check src/a.navi 2>&1 | grep '^Diff in' | tr -d '\r')
r2=$(cd "$fp" && "$navi" fmt --check loose 2>&1 | grep '^Diff in' | tr -d '\r')
if [ "$r1" = "Diff in src/a/b.navi:" ] && [ "$r2" = "Diff in loose/sub/y.navi:" ]; then echo "ok   navi fmt module files and directories"; else echo "FAIL navi fmt module files and directories: $r1 / $r2"; fail=1; fi
# navi fmt: tests/fmt/x.navi formats to x.out, which stays as it is;
# --check reports a file that would change and passes one that would not.
for f in tests/fmt/*.navi; do
	want="${f%.navi}.out"
	if "$navi" fmt - < "$f" > "$tmp/fmt.out" 2>&1 && cmp -s "$tmp/fmt.out" "$want" \
		&& "$navi" fmt - < "$want" > "$tmp/fmt2.out" 2>&1 && cmp -s "$tmp/fmt2.out" "$want"; then
		echo "ok   navi fmt $f"
	else
		echo "FAIL navi fmt $f"; diff "$want" "$tmp/fmt.out" | head -20; fail=1
	fi
done
cp tests/fmt/exprs.navi "$tmp/check.navi"
set +e
"$navi" fmt --check "$tmp/check.navi" > /dev/null 2>&1; c1=$?
"$navi" fmt "$tmp/check.navi" > /dev/null 2>&1; c2=$?
"$navi" fmt --check "$tmp/check.navi" > /dev/null 2>&1; c3=$?
set -e
if [ "$c1" = 1 ] && [ "$c2" = 0 ] && [ "$c3" = 0 ] && cmp -s "$tmp/check.navi" tests/fmt/exprs.out; then
	echo "ok   navi fmt --check"
else
	echo "FAIL navi fmt --check ($c1 $c2 $c3)"; fail=1
fi
# comment_width from navi.toml's [fmt] table, and --comment-width over it.
mkdir -p "$tmp/cw/src"
printf '[package]\nname = "cw"\n\n[fmt]\ncomment_width = 40\n' > "$tmp/cw/navi.toml"
long='// one two three four five six seven eight nine ten'
printf '%s\nfn main() {}\n' "$long" > "$tmp/cw/src/main.navi"
"$navi" fmt --comment-width 100 "$tmp/cw" > /dev/null 2>&1
w100=$(cat "$tmp/cw/src/main.navi")
"$navi" fmt "$tmp/cw" > /dev/null 2>&1
w40=$(cat "$tmp/cw/src/main.navi")
if [ "$w100" = "$(printf '%s\nfn main() {}' "$long")" ] \
	&& [ "$w40" = "$(printf '// one two three four five six seven\n// eight nine ten\nfn main() {}')" ]; then
	echo "ok   navi fmt comment_width"
else
	echo "FAIL navi fmt comment_width"; echo "$w100"; echo "$w40"; fail=1
fi
# navi lsp: the recorded session tests/lsp/session.jsonl (one message a
# line, the repository's path as @ROOT@) answers as tests/lsp/session.out.
root=$(pwd)
# Windows: navi.exe sees C:/dir, which a URI writes as file:///C:/dir.
uroot=$root
if [ "$os" = windows ]; then root=$(pwd -W); uroot=/$root; fi
sed "s#@ROOT@#$uroot#g" tests/lsp/session.jsonl | LC_ALL=C awk '{ printf "Content-Length: %d\r\n\r\n%s", length($0), $0 }' \
	| NAVI_STD="$root/lib/std" "$navi" lsp 2>/dev/null | perl -0777 -pe 's/Content-Length: \d+\r\n\r\n/\n/g' \
	| sed "s#$uroot#@ROOT@#g" | sed '/^$/d' > "$tmp/lsp.out"
if cmp -s "$tmp/lsp.out" tests/lsp/session.out; then
	echo "ok   navi lsp tests/lsp/session.jsonl"
else
	echo "FAIL navi lsp tests/lsp/session.jsonl"; diff tests/lsp/session.out "$tmp/lsp.out" | head -20; fail=1
fi
# The same for derives (tests/derive/session.jsonl): hovering a derive
# shows its code, a derive macro's name goes to its function.
sed "s#@ROOT@#$uroot#g" tests/derive/session.jsonl | LC_ALL=C awk '{ printf "Content-Length: %d\r\n\r\n%s", length($0), $0 }' \
	| NAVI_STD="$root/lib/std" "$navi" lsp 2>/dev/null | perl -0777 -pe 's/Content-Length: \d+\r\n\r\n/\n/g' \
	| sed "s#$uroot#@ROOT@#g" | sed '/^$/d' > "$tmp/lsp.out"
if cmp -s "$tmp/lsp.out" tests/derive/session.out; then
	echo "ok   navi lsp tests/derive/session.jsonl"
else
	echo "FAIL navi lsp tests/derive/session.jsonl"; diff tests/derive/session.out "$tmp/lsp.out" | head -20; fail=1
fi
# The front end: tests/syntax parses; in tests/resolve (name resolution),
# tests/types and tests/check (type checking) the files of ok/ and sigs/
# have no errors and those of err/ exactly the errors annotated with
# "//~ ERROR text" (see annotations).
front() {
	"$navi" "$1" "$2" > "$tmp/front.out" 2>&1
	# (A diagnostic's notes, the indented lines under it, are checked when
	# the file says one: //~ NOTE text, as rustc's ui tests.)
	if grep -q '//~.*NOTE' "$2"; then
		grep -E '^error |^  [^ ].*: note: ' "$tmp/front.out" | diags > "$tmp/diag.got"
	else
		grep '^error ' "$tmp/front.out" | diags > "$tmp/diag.got"
	fi
	annotations "$2" > "$tmp/diag.want"
	# "// sig: text": an item's signature (types-dump's sig lines) is text.
	grep -o '// sig: .*' "$2" | sed 's#// sig: ##' > "$tmp/sig.want"
	grep '^sig ' "$tmp/front.out" | sed -E 's/^sig [0-9]+ //' > "$tmp/sig.got"
	if ! match_diags; then
		echo "FAIL $2 ($1)"; head -20 "$tmp/diag.diff"; fail=1
	elif grep -Fxv -f "$tmp/sig.got" "$tmp/sig.want" > "$tmp/sig.diff"; then
		echo "FAIL $2 (signatures)"; sed 's/^/missing: /' "$tmp/sig.diff" | head -20; fail=1
	else
		echo "ok   $2"
	fi
}
for f in tests/syntax/*.navi; do
	if "$navi" parse "$f" > "$tmp/parse.out" 2>&1; then echo "ok   $f"; else echo "FAIL $f (parse)"; head -5 "$tmp/parse.out"; fail=1; fi
done
for f in tests/resolve/*/*.navi; do front resolve-dump "$f"; done
# tests/own: programs of ownership semantics (docs/ownership.md), with
# lib/std2. (Set and put back: sh keeps an assignment before a function.)
old_std=${NAVI_STD-}
export NAVI_STD="$root/lib/std2"
for f in tests/own/resolve/*/*.navi; do front resolve-dump "$f"; done
for f in tests/own/types/*/*.navi tests/own/borrowck/*/*.navi; do front types-dump "$f"; done
# tests/own/mir: x.navi's MIR (moves, drops, storage) is x.out.
for f in tests/own/mir/*.navi; do
	"$navi" mir-dump "$f" > "$tmp/mir.out" 2>&1
	if cmp -s "$tmp/mir.out" "${f%.navi}.out"; then echo "ok   $f"; else echo "FAIL $f"; diff "${f%.navi}.out" "$tmp/mir.out" | head -20; fail=1; fi
done
exe=
if [ "$os" = windows ]; then exe=.exe; fi
# All of lib/std2 checked (types, moves, borrows): a program builds only
# the std functions it uses, unchecked.
if "$navi" build -d checkstd -o "$tmp/own_check$exe" tests/own/run/hello.navi > "$tmp/own.out" 2>&1; then
	echo "ok   lib/std2 (checkstd)"
else
	echo "FAIL lib/std2 (checkstd)"; head -20 "$tmp/own.out"; fail=1
fi
# tests/own/run: programs compiled and run (docs/codegen-own.md); x.navi's
# output (stdout and stderr) is x.out, its exit status 0 or what a line
# "// exit: n" says; its standard input x.in if there is one.
for f in tests/own/run/*.navi; do
	want=$(sed -n 's#^// exit: ##p' "$f")
	if ! "$navi" build -o "$tmp/own_run$exe" "$f" > "$tmp/own.out" 2>&1; then
		echo "FAIL $f (build)"; head -20 "$tmp/own.out"; fail=1; continue
	fi
	st=0
	in=/dev/null
	if [ -f "${f%.navi}.in" ]; then in="${f%.navi}.in"; fi
	"$tmp/own_run$exe" < "$in" > "$tmp/own.out" 2>&1 || st=$?
	if [ "$st" != "${want:-0}" ]; then
		echo "FAIL $f (exit status $st)"; head -20 "$tmp/own.out"; fail=1
	elif cmp -s "$tmp/own.out" "${f%.navi}.out"; then echo "ok   $f"; else echo "FAIL $f"; diff "${f%.navi}.out" "$tmp/own.out" | head -20; fail=1; fi
done
# tests/own/builderr: programs whose build fails with the errors found
# when the code is made (Send of what closures and async blocks hold:
# docs/async.md); x.navi's are x.out.
for f in tests/own/builderr/*.navi; do
	if "$navi" build -o "$tmp/own_run$exe" "$f" > "$tmp/own.out" 2>&1; then
		echo "FAIL $f (built)"; fail=1
	elif cmp -s "$tmp/own.out" "${f%.navi}.out"; then echo "ok   $f"; else echo "FAIL $f"; diff "${f%.navi}.out" "$tmp/own.out" | head -20; fail=1; fi
done
# tests/own/abort: [profile] panic = "abort": the message, then the process
# ends abnormally (SIGABRT; not 101).
st=0
(cd tests/own/abort && "$navi" run > "$tmp/abort.out" 2>&1) || st=$?
if [ "$st" = 0 ] || [ "$st" = 101 ]; then
	echo "FAIL tests/own/abort (exit status $st)"; fail=1
elif grep -v '^navi: ' "$tmp/abort.out" | cmp -s - tests/own/abort/want.out; then echo "ok   tests/own/abort"; else echo "FAIL tests/own/abort"; diff tests/own/abort/want.out "$tmp/abort.out" | head; fail=1; fi
# navi test with ownership semantics: tests/own/harness's passing and
# failing tests (panic messages name the file: left out); tests/own/test's
# #[test] functions all pass.
set +e
"$navi" test tests/own/harness/harness.navi > "$tmp/own_harness.out" 2>/dev/null
code=$?
set -e
got_out=$(grep -v ' panicked at ' "$tmp/own_harness.out")
if [ "$got_out" = "$(cat tests/own/harness/expected.out)" ] && [ "$code" = 1 ]; then
	echo "ok   navi test tests/own/harness"
else
	echo "FAIL navi test tests/own/harness (exit $code)"; echo "$got_out"; fail=1
fi
if ls tests/own/test/*.navi > /dev/null 2>&1; then
	"$navi" test --timeout 5m tests/own/test/*.navi || fail=1
fi
if [ -n "$old_std" ]; then NAVI_STD=$old_std; else unset NAVI_STD; fi
# Dependencies (see compiler/src/deps.navi): app needs foo (a path, as f)
# and bar v1.0.0 (git); foo needs util (a path) and bar v1.1.0, so both
# versions of bar are in app. navi.lock keeps a tag that moves; navi update
# follows it.
d=$tmp/deps
mkdir -p "$d/bar/src" "$d/util/src" "$d/foo/src" "$d/app/src"
dd=$d
gu=file://$d
if [ "$os" = windows ]; then dd=$(cygpath -m "$d"); gu=file:///$dd; fi
g() { git -C "$d/bar" -c user.email=t@t -c user.name=t "$@" > /dev/null; }
printf '[package]\nname = "bar"\n' > "$d/bar/navi.toml"
printf 'pub struct Version { pub n: i32 }\npub fn version() -> Version { Version { n: %s } }\n' 100 > "$d/bar/src/lib.navi"
g init -q && g add -A && g commit -qm one && g tag v1.0.0
printf 'pub struct Version { pub n: i32 }\npub fn version() -> Version { Version { n: %s } }\n' 110 > "$d/bar/src/lib.navi"
g commit -qam two && g tag -a v1.1.0 -m two
printf '[package]\nname = "util"\n' > "$d/util/navi.toml"
printf 'pub fn twice(x: i32) -> i32 { x * 2 }\n' > "$d/util/src/lib.navi"
printf '[package]\nname = "foo"\n\n[dependencies]\nutil = { path = "../util" }\nbar = { git = "%s/bar", tag = "v1.1.0" }\n' "$gu" > "$d/foo/navi.toml"
printf 'pub fn value() -> i32 { util::twice(21) }\npub fn bar_n() -> i32 { bar::version().n }\npub fn get() -> bar::Version { bar::version() }\n' > "$d/foo/src/lib.navi"
printf '[package]\nname = "app"\n\n[dependencies]\nf = { path = "../foo" }\nbar = { git = "%s/bar", tag = "v1.0.0" }\n' "$gu" > "$d/app/navi.toml"
printf 'fn main() { println(`${f::value()} ${f::bar_n()} ${bar::version().n}`); }\n' > "$d/app/src/main.navi"
deps() { (cd "$d/app" && NAVI_PKG="$dd/pkg" "$navi" "$@" 2>&1); }
r1=$(deps build -o app . > /dev/null && "$d/app/app") || true
locked=$(grep -c '^commit = ' "$d/app/navi.lock" 2> /dev/null) || true
printf 'pub struct Version { pub n: i32 }\npub fn version() -> Version { Version { n: %s } }\n' 101 > "$d/bar/src/lib.navi"
g commit -qam moved && g tag -f v1.0.0
r2=$(deps build -o app . > /dev/null && "$d/app/app") || true
r3=$(deps update > /dev/null && deps build -o app . > /dev/null && "$d/app/app") || true
printf 'fn take(v: bar::Version) -> i32 { v.n }\nfn main() { println(`${take(f::get())}`); }\n' > "$d/app/src/main.navi"
r4=$(deps build -o app . | sed -E 's#^[^ ]*:[0-9]+:[0-9]+: ##')
if [ "$r1" = "42 110 100" ] && [ "$locked" = 2 ] && [ "$r2" = "42 110 100" ] && [ "$r3" = "42 110 101" ] \
	&& [ "$r4" = "mismatched types: expected bar@v1.0.0::Version, found bar::Version" ]; then
	echo "ok   dependencies"
else
	echo "FAIL dependencies"; printf '%s\n' "$r1" "$locked" "$r2" "$r3" "$r4"; fail=1
fi
# A git dev-dependency (docs/packages.md): a build neither fetches nor
# locks it, a test does, and a build after keeps what navi.lock has.
mkdir -p "$d/devapp/src"
printf '[package]\nname = "devapp"\n\n[dev-dependencies]\nbar = { git = "%s/bar", tag = "v1.1.0" }\n' "$gu" > "$d/devapp/navi.toml"
printf 'fn main() {\n    println("devapp");\n}\n\n#[test]\nfn uses_bar() {\n    assert_eq(bar::version().n, 110);\n}\n' > "$d/devapp/src/main.navi"
dev() { (cd "$d/devapp" && NAVI_PKG="$dd/devpkg" "$navi" "$@" 2>&1); }
v1=$(dev build) || true
l1=$(grep -c '^commit = ' "$d/devapp/navi.lock" 2> /dev/null) || true
f1=$(ls "$dd/devpkg" 2> /dev/null | wc -l | tr -d ' ')
v2=$(dev test | tail -1) || true
l2=$(grep -c '^commit = ' "$d/devapp/navi.lock" 2> /dev/null) || true
v3=$(dev build) || true
l3=$(grep -c '^commit = ' "$d/devapp/navi.lock" 2> /dev/null) || true
if [ -z "$v1" ] && [ "$l1" != 1 ] && [ "$f1" = 0 ] && [ "$v2" = "1 passed, 0 failed" ] && [ "$l2" = 1 ] && [ -z "$v3" ] && [ "$l3" = 1 ]; then
	echo "ok   dev-dependencies and navi.lock"
else
	echo "FAIL dev-dependencies and navi.lock"; printf '%s\n' "build: $v1 ($l1, $f1)" "test: $v2 ($l2)" "build: $v3 ($l3)"; fail=1
fi
# The crates a build needs compiled each once, a and b at once
# (docs/build-graph.md): the program is the same with -j 1 and -j 3 (a, b
# and c compiled again for each: a comment of their own makes new keys;
# std is in the cache); a dependency's errors are reported once, as the
# build reads them from its source.
d=$tmp/graph
mkdir -p "$d/a/src" "$d/b/src" "$d/c/src" "$d/app/src" "$d/o1" "$d/o2"
printf '[package]\nname = "a"\nversion = "1.2.3"\n' > "$d/a/navi.toml"
printf '[package]\nname = "b"\n' > "$d/b/navi.toml"
printf '[package]\nname = "c"\n\n[dependencies]\na = { path = "../a" }\nb = { path = "../b" }\n' > "$d/c/navi.toml"
printf '[package]\nname = "app"\n\n[dependencies]\nc = { path = "../c" }\na = { path = "../a" }\n' > "$d/app/navi.toml"
printf 'fn main() { println(`${c::c()} ${a::a()} ${std::build::var("x").unwrap_or("-")}`); }\n' > "$d/app/src/main.navi"
gsrc() {
	printf 'pub fn a() -> i32 { std::build::package_version().len() as i32 }\n// %s\n' "$1" > "$d/a/src/lib.navi"
	printf 'pub fn b() -> i32 { %s }\n// %s\n' "$2" "$1" > "$d/b/src/lib.navi"
	printf 'pub fn c() -> i32 { a::a() + b::b() }\n// %s\n' "$1" > "$d/c/src/lib.navi"
}
gb() { (cd "$d/app" && "$navi" build --var x=7 -j "$1" -o "$d/$2/app" 2>&1); }
gsrc "$$-1-$(date +%s)" 2
g1=$(gb 1 o1 && "$d/o1/app") || true
gsrc "$$-2-$(date +%s)" 2
g2=$(gb 3 o2 && "$d/o2/app") || true
gsrc "$$-3-$(date +%s)" '"2"'
e1=$(gb 3 o1) || true
if [ "$g1" = "7 5 7" ] && [ "$g2" = "$g1" ] && cmp -s "$d/o1/app" "$d/o2/app" \
	&& [ "$(printf '%s\n' "$e1" | grep -c 'b/src/lib.navi:1:.*mismatched types')" = 1 ] \
	&& [ "$(printf '%s\n' "$e1" | wc -l | tr -d ' ')" = 1 ]; then
	echo "ok   dependencies compiled at once"
else
	echo "FAIL dependencies compiled at once"; printf '%s\n' "$g1" "$g2" "$e1"; fail=1
fi
# navi test of two projects needing the same crate compiles it once,
# before testing them (docs/build-graph.md step 2): its warning is printed
# once (each project's process finds it in the cache).
d=$tmp/graph2
mkdir -p "$d/shared/src" "$d/p1/src" "$d/p2/src"
printf '[package]\nname = "shared"\n' > "$d/shared/navi.toml"
printf 'pub fn s(x: i32) -> i32 {\n    match x {\n        _ => 1,\n        0 => 2,\n    }\n}\n// %s\n' "$$-$(date +%s)" > "$d/shared/src/lib.navi"
for p in p1 p2; do
	printf '[package]\nname = "%s"\n\n[dependencies]\nshared = { path = "../shared" }\n' $p > "$d/$p/navi.toml"
	printf 'pub fn f() -> i32 { shared::s(0) }\n#[test]\nfn t() { assert_eq(f(), 1); }\n' > "$d/$p/src/lib.navi"
done
t2=$("$navi" test -j 2 "$d/p1" "$d/p2" 2>&1)
if [ "$(printf '%s\n' "$t2" | grep -c 'unreachable pattern')" = 1 ] && [ "$(printf '%s\n' "$t2" | grep -c '^ok')" = 2 ]; then
	echo "ok   navi test compiles a crate two paths need once"
else
	echo "FAIL navi test compiles a crate two paths need once"; printf '%s\n' "$t2"; fail=1
fi
# Generic code instantiated by two crates for element types of different
# sizes: the group of either has one instance, so its calls are static and
# differ; each crate's copy must keep its own symbol (it shared one, and
# the linker kept one copy: lib's numbers came out as "1,49,49").
d=$tmp/split
mkdir -p "$d/lib/src" "$d/app/src"
printf '[package]\nname = "lib"\n' > "$d/lib/navi.toml"
printf 'pub fn texts(v: &Vec<u16>) -> String {\n    let s: Vec<String> = v.iter().map(|a: &u16| -> String { a.to_string() }).collect();\n    s.join(",")\n}\n' > "$d/lib/src/lib.navi"
printf '[package]\nname = "app"\n\n[dependencies]\nlib = { path = "../lib" }\n' > "$d/app/navi.toml"
printf 'fn main() {\n    let mut big: Vec<[u64; 4]> = Vec::new();\n    big.push([7, 0, 0, 0]);\n    big.push([8, 0, 0, 0]);\n    let s: Vec<String> = big.iter().map(|b: &[u64; 4]| -> String { b[0].to_string() }).collect();\n    let mut v: Vec<u16> = Vec::new();\n    v.push(1);\n    v.push(2);\n    v.push(3);\n    println(`${s.join(",")} ${lib::texts(&v)}`);\n}\n' > "$d/app/src/main.navi"
r=$(cd "$d/app" && "$navi" run 2>&1 | tail -1) || true
if [ "$r" = "7,8 1,2,3" ]; then echo "ok   generic code in two crates"; else echo "FAIL generic code in two crates: $r"; fail=1; fi
# std::build: each crate's package (navi.toml) and --var, as constants;
# a new version or --var value is a new build, a dependency keeps its own
# package (and reads --var naming std::build in a use tree: the build cache
# compiles it again for another value); clap's derive takes the version
# from it.
d=$tmp/buildinfo
mkdir -p "$d/lib/src" "$d/app/src"
printf '[package]\nname = "lib"\nversion = "0.3.0"\n' > "$d/lib/navi.toml"
printf 'use std::{build, fmt};\npub fn v() -> &str { build::package_version() }\n#[inline(never)]\npub fn c() -> &str { build::var("commit").unwrap_or("-") }\npub fn f(x: &dyn fmt::Display) -> String { x.to_string() }\n' > "$d/lib/src/lib.navi"
printf '[package]\nname = "app"\nversion = "1.2.0"\ndescription = "Demo"\nauthors = ["A", "B"]\nlicense = "MIT"\n\n[dependencies]\nlib = { path = "../lib" }\n' > "$d/app/navi.toml"
printf 'use std::cli::Parser;\n#[derive(Parser)]\n#[command(version, about)]\nstruct Cli {}\nfn main() {\n    if std::env::args().count() > 1 { Cli::parse(); }\n    println(`${std::build::package_name()} ${std::build::package_version()} ${std::build::package_description()} ${lib::v()} ${std::build::var("commit").unwrap_or("-")} ${std::build::package_authors()} ${std::build::package_license()} ${lib::c()}`);\n}\n' > "$d/app/src/main.navi"
b1=$(cd "$d/app" && "$navi" run 2>&1 | tail -1) || true
b2=$(cd "$d/app" && "$navi" run --var commit=abc 2>&1 | tail -1) || true
printf '[package]\nname = "lib"\nversion = "0.4.0"\n' > "$d/lib/navi.toml"
b3=$(cd "$d/app" && "$navi" run 2>&1 | tail -1) || true
b4=$(cd "$d/app" && "$navi" run -- --version 2>&1 | tail -1) || true
if [ "$b1" = "app 1.2.0 Demo 0.3.0 - A, B MIT -" ] && [ "$b2" = "app 1.2.0 Demo 0.3.0 abc A, B MIT abc" ] && [ "$b3" = "app 1.2.0 Demo 0.4.0 - A, B MIT -" ] && [ "$b4" = "app 1.2.0" ]; then
	echo "ok   std::build"
else
	echo "FAIL std::build"; printf '%s\n' "$b1" "$b2" "$b3" "$b4"; fail=1
fi
# A panic escaping a C callback ends the program as an uncaught panic does
# (exit 101) after the callback's own defers: unwinding stops at C's frames
# (it walked into them and crashed).
d=$tmp/cbpanic
mkdir -p "$d"
printf 'extern "C" {\n    fn qsort(base: *mut u8, n: usize, size: usize, cmp: extern "C" fn(*const u8, *const u8) -> i32);\n}\nextern "C" fn cmp(a: *const u8, b: *const u8) -> i32 {\n    defer println("callback defer");\n    if unsafe { *(a as *const i32) } == 3 { panic("boom in callback"); }\n    0\n}\nfn main() {\n    defer println("main defer");\n    let mut v = [5i32, 3, 1, 4];\n    unsafe { qsort(&mut v as *mut [i32; 4] as *mut u8, 4, 4, cmp); }\n    println("after");\n}\n' > "$d/main.navi"
c=0; o=$(cd "$d" && "$navi" run main.navi 2>&1) || c=$?
if [ "$c" = 101 ] && echo "$o" | grep -q "boom in callback" && ! echo "$o" | grep -q "main defer\|after"; then echo "ok   panic in a C callback"; else echo "FAIL panic in a C callback (exit $c)"; echo "$o" | tail -5; fail=1; fi
# A log record's target is the module path the compiler gives the caller
# (it was derived from the file's path: the directory's name, not the
# package's).
d=$tmp/logdir/not-the-name
mkdir -p "$d/src/net"
printf '[package]\nname = "app"\n' > "$d/navi.toml"
printf 'mod net;\nuse std::log::{self, LevelFilter, Log, Metadata, Record};\nstruct P;\nimpl Log for P {\n    fn enabled(&self, m: &Metadata) -> bool { true }\n    fn log(&self, r: &Record) { println(r.target()); }\n    fn flush(&self) {}\n}\nfn main() { log::set_logger(&P).unwrap(); log::set_max_level(LevelFilter::Trace); log::info("a"); net::go(); }\n' > "$d/src/main.navi"
printf 'pub fn go() { std::log::info("b"); }\n' > "$d/src/net/mod.navi"
o=$(cd "$d" && "$navi" run 2>&1 | tr '\n' ' ')
if [ "$o" = "app app::net " ]; then echo "ok   log targets are module paths"; else echo "FAIL log targets are module paths: $o"; fail=1; fi
# Test functions' signatures, #[should_panic] and #[ignore] are checked
# with the crate: every one wrong reported at its position (the driver
# printed the first, without one).
d=$tmp/badtests
mkdir -p "$d"
printf '#[test]\nfn takes_arg(x: i32) {}\n#[test]\nfn returns() -> i32 { 1 }\n#[test]\n#[should_panic(wrong)]\nfn bad_panic() {}\n#[test]\n#[ignore(why)]\nfn bad_ignore() {}\n' > "$d/t.navi"
o=$(cd "$d" && "$navi" test --no-run t.navi 2>&1 | grep -c '^t.navi:\([247]\|10\):4: ') || true
if [ "$o" = 4 ]; then echo "ok   test signatures checked with the crate"; else echo "FAIL test signatures checked with the crate ($o of 4 reported)"; fail=1; fi
# #[ignore]d tests run with --ignored (only them) or --include-ignored.
o=$(NAVI_TRACEBACK=none "$navi" test tests/harness -- --ignored 2>/dev/null | grep -c '^--- FAIL: tests::\(slow\|online\)') || true
o2=$(NAVI_TRACEBACK=none "$navi" test tests/harness -- --include-ignored 2>/dev/null | grep -c '^--- FAIL: tests::') || true
if [ "$o" = 2 ] && [ "$o2" = 4 ]; then echo "ok   ignored tests run when asked"; else echo "FAIL ignored tests run when asked ($o of 2, $o2 of 4)"; fail=1; fi
# A function longer than an arm64 conditional branch reaches (1 MiB): it
# is made again with long branches (it failed to build).
d=$tmp/longfn
mkdir -p "$d"
{
	printf 'fn big(n: i64) -> i64 {\n    let mut s: i64 = 0;\n    let mut i: i64 = 0;\n    while i < n {\n'
	k=0
	while [ $k -lt 4000 ]; do printf '        if i %% %d == %d { s += %d; }\n' $((k + 2)) $((k % 7)) $k; k=$((k + 1)); done
	printf '        i += 1;\n    }\n    s\n}\nfn main() { println(`${big(3)}`); }\n'
} > "$d/main.navi"
o=$(cd "$d" && "$navi" run main.navi 2>&1 | tail -1)
if [ "$o" = "3431142" ]; then echo "ok   a function longer than a conditional branch reaches"; else echo "FAIL a function longer than a conditional branch reaches: $o"; fail=1; fi
# The same program with std compiled here and with std read from its
# export data (the cache): derived code's positions are the user's file's
# either way (from export data they were the generated file's).
d=$tmp/warmcold
mkdir -p "$d/a" "$d/b" "$d/c"
printf '#[derive(Clone, Debug, PartialEq)]\nstruct P { a: Vec<i32>, b: Option<String> }\nfn main() {\n    let p = P { a: Vec::from([1]), b: Some("x".to_string()) };\n    println(`${p.clone() == p} ${p:?} ${Some(3).clone():?}`);\n}\n' > "$d/m.navi"
NAVI_CACHE=off "$navi" build -o "$d/a/m" "$d/m.navi" > /dev/null 2>&1
NAVI_CACHE="$d/cache" "$navi" build -o "$d/b/m" "$d/m.navi" > /dev/null 2>&1
NAVI_CACHE="$d/cache" "$navi" build -a -o "$d/c/m" "$d/m.navi" > /dev/null 2>&1
if cmp -s "$d/a/m" "$d/b/m" && cmp -s "$d/a/m" "$d/c/m"; then echo "ok   the same program with std from source and from the cache"; else echo "FAIL the same program with std from source and from the cache"; fail=1; fi
# navi clean: --cache empties the build cache but for the git dependencies'
# checkouts in it, --pkg removes those; nothing named is an error.
d=$tmp/clean
mkdir -p "$d/cache/pkg/dep"
echo x > "$d/cache/pkg/dep/f"
printf 'fn main() { println("hi"); }\n' > "$d/m.navi"
NAVI_CACHE="$d/cache" "$navi" build -o "$d/m" "$d/m.navi" > /dev/null 2>&1
n1=$(ls "$d/cache" | wc -l)
NAVI_CACHE="$d/cache" NAVI_PKG="$d/cache/pkg" "$navi" clean --cache > /dev/null 2>&1
left=$(ls "$d/cache")
NAVI_CACHE="$d/cache" NAVI_PKG="$d/cache/pkg" "$navi" clean --pkg > /dev/null 2>&1
gone=$([ -e "$d/cache/pkg" ] && echo no || echo yes)
set +e
"$navi" clean > /dev/null 2>&1
code=$?
set -e
if [ "$n1" -gt 2 ] && [ "$left" = pkg ] && [ "$gone" = yes ] && [ "$code" = 2 ]; then echo "ok   navi clean"; else echo "FAIL navi clean ($n1 entries; left: $left; pkg gone: $gone; no flag: $code)"; fail=1; fi
# MIR's invariants after every pass (docs/refactor.md D2): the compiler
# itself, with std (std built here: the check runs where MIR is made).
d=$tmp/mircheck
mkdir -p "$d"
o=$(NAVI_CACHE="$d/cache" "$navi" build -d mircheck -o "$d/navi" compiler 2>&1 | grep '^mircheck:')
if [ -n "$o" ] && ! printf '%s\n' "$o" | grep -v ', 0 problems$' > /dev/null; then echo "ok   MIR checked after every pass"; else echo "FAIL MIR checked after every pass"; printf '%s\n' "$o" | grep -v ', 0 problems$' | head -20; fail=1; fi
for f in tests/types/*/*.navi tests/check/*/*.navi; do front types-dump "$f"; done
# The compiler's own unit tests (#[cfg(test)] modules).
set +e
got=$("$navi" test compiler 2>&1)
code=$?
set -e
if [ "$code" = 0 ]; then echo "ok   navi test compiler ($(echo "$got" | tail -1))"; else echo "FAIL navi test compiler"; echo "$got" | grep -v '^ok ' | head -30; fail=1; fi
# Projects (as Cargo's): navi new and init, navi.toml found from a
# directory below, target/, navi run; a workspace with members by pattern,
# an excluded crate, workspace dependencies, building and testing every
# member at the root (unit and integration tests, NAVI_BIN_EXE_name), -p.
pj=$tmp/projects
mkdir -p "$pj"
pr() { (cd "$pj/$1" && shift && "$navi" "$@" 2>&1); }
p_ok=1
p_fail() { echo "FAIL projects: $*"; p_ok=0; fail=1; }
pr . new --vcs none one > /dev/null || p_fail "navi new"
printf 'fn main() {\n    let a: Vec<String> = std::env::args().collect();\n    println(`args ${a[1..].join(" ")}`);\n    std::process::exit(3);\n}\n' > "$pj/one/src/main.navi"
pr one/src build > /dev/null || p_fail "build below the crate"
[ -x "$pj/one/target/one" ] || [ -f "$pj/one/target/one.exe" ] || p_fail "no target/one"
set +e
r=$(pr one run -- x y); c=$?
set -e
[ "$r" = "args x y" ] && [ "$c" = 3 ] || p_fail "navi run: $r ($c)"
mkdir -p "$pj/none/src" && printf 'fn main() {}\n' > "$pj/none/src/main.navi"
case "$(pr none build)" in *"could not find navi.toml"*) ;; *) p_fail "a directory without navi.toml" ;; esac
mkdir -p "$pj/ws"
printf '[workspace]\nmembers = [\n    "app",\n]\nexclude = ["crates/old"]\n\n[workspace.dependencies]\nutil = { path = "crates/util" }\n' > "$pj/ws/navi.toml"
pr ws new --vcs none app > /dev/null && pr ws new --vcs none --lib crates/util > /dev/null || p_fail "navi new in a workspace"
grep -q '"crates/util",' "$pj/ws/navi.toml" || p_fail "new did not add the member: $(cat "$pj/ws/navi.toml")"
printf '\nutil = { workspace = true }\n' >> "$pj/ws/app/navi.toml"
printf 'fn main() { println(`twice ${util::twice(21)}`); }\n#[test]\nfn unit() { assert_eq(util::twice(2), 4); }\n' > "$pj/ws/app/src/main.navi"
mkdir -p "$pj/ws/app/tests" "$pj/ws/crates/util/tests"
printf '#[test]\nfn runs_the_program() {\n    let out = std::process::Command::new(std::env::var("NAVI_BIN_EXE_app").unwrap()).output().unwrap();\n    assert_eq(String::from_utf8(out.stdout).unwrap(), "twice 42\\n");\n}\n' > "$pj/ws/app/tests/cli.navi"
printf 'pub fn twice(x: i32) -> i32 { x * 2 }\n' > "$pj/ws/crates/util/src/lib.navi"
printf 'use util::twice;\n#[test]\nfn from_outside() { assert_eq(twice(5), 10); }\n' > "$pj/ws/crates/util/tests/api.navi"
mkdir -p "$pj/ws/crates/old/src" && printf '[package]\nname = "old"\n' > "$pj/ws/crates/old/navi.toml" && printf 'fn main() {}\n' > "$pj/ws/crates/old/src/main.navi"
pr ws build > /dev/null || p_fail "build the workspace"
[ "$(pr ws run)" = "twice 42" ] || p_fail "run in the workspace"
r=$(pr ws test)
[ "$(echo "$r" | grep -c '1 passed, 0 failed')" = 3 ] || p_fail "test the workspace: $r"
[ "$(echo "$r" | grep -c 'Running')" = 4 ] || p_fail "test the workspace: $r"
# (Its test programs run at once, shown in order: docs/build-graph.md.)
[ "$(echo "$r" | grep 'Running' | tr -s ' ' | tr '\n' '|')" = " Running unit tests app/src/main.navi| Running app/tests/cli.navi| Running unit tests crates/util/src/lib.navi| Running crates/util/tests/api.navi|" ] || p_fail "test the workspace's order: $r"
case "$(pr ws build -p nope)" in *"no crate called nope"*) ;; *) p_fail "-p nope" ;; esac
pr ws/crates/old build > /dev/null || p_fail "an excluded crate builds alone"
[ -f "$pj/ws/crates/old/target/old" ] || [ -f "$pj/ws/crates/old/target/old.exe" ] || p_fail "no target of the excluded crate"
mkdir -p "$pj/ws/stray/src" && printf '[package]\nname = "stray"\n' > "$pj/ws/stray/navi.toml" && printf 'fn main() {}\n' > "$pj/ws/stray/src/main.navi"
case "$(pr ws/stray build)" in *"not one of its members"*) ;; *) p_fail "a crate below a workspace, not a member" ;; esac
# A package's targets (docs/packages.md: tests/packages/kit): a library,
# its main program and two of src/bin, each using the library; build, run
# --bin, test (each target's unit tests, tests/ with every
# NAVI_BIN_EXE_NAME, the library's doctests only), fmt of src/bin; a
# package depending on its library (tests/packages/user).
cp -R tests/packages/kit tests/packages/user tests/packages/check "$pj/"
k=$pj/kit
pr kit build > /dev/null || p_fail "build the targets of a package: $(pr kit build)"
for b in kit hello tool; do [ -f "$k/target/$b" ] || [ -f "$k/target/$b.exe" ] || p_fail "no target/$b"; done
case "$(pr kit run)" in *"has 3 programs (kit, hello, tool): choose one with --bin"*) ;; *) p_fail "run with three programs: $(pr kit run)" ;; esac
[ "$(pr kit run --bin hello)" = "hello 2" ] && [ "$(pr kit run --bin tool)" = "tool opts" ] && [ "$(pr kit run --bin kit)" = "kit 42 2" ] || p_fail "run --bin"
case "$(pr kit build --bin nope)" in *"no program called nope (kit, hello, tool)"*) ;; *) p_fail "build --bin nope: $(pr kit build --bin nope)" ;; esac
r=$(pr kit test)
[ "$(echo "$r" | grep 'Running' | tr -s ' ' | tr '\n' '|')" = " Running unit tests src/lib.navi| Running unit tests src/main.navi| Running unit tests src/bin/hello.navi| Running unit tests src/bin/tool/main.navi| Running tests/cli.navi| Running Doc-tests kit|" ] || p_fail "test the targets of a package: $r"
[ "$(echo "$r" | grep -c '1 passed, 0 failed')" = 4 ] || p_fail "test the targets of a package: $r"
r=$(pr kit test --bin hello)
[ "$(echo "$r" | grep 'Running' | tr -s ' ')" = " Running unit tests src/bin/hello.navi" ] || p_fail "test --bin: $r"
[ "$(pr user run)" = "8" ] || p_fail "a library whose package has programs, depended on: $(pr user run)"
# (user's dev-dependency, a git repository that is not there, is neither
# fetched nor locked by a build; kit's, check, depends on kit: kit's tests
# above use it.)
grep -q nowhere "$pj/user/navi.lock" 2> /dev/null && p_fail "a build locked a dev-dependency"
# A dev-dependency is the tests': a program may not use it.
cp -R "$k" "$pj/kit2"
printf '\nfn uses_check() -> i64 {\n    check::quadruple(1)\n}\n' >> "$pj/kit2/src/main.navi"
case "$(pr kit2 build)" in *"cannot find"*"check"*) ;; *) p_fail "a program using a dev-dependency: $(pr kit2 build)" ;; esac
pr kit fmt --check . > /dev/null || p_fail "fmt --check of a package with src/bin: $(pr kit fmt --check .)"
# Several targets build at once, each in a process of its own after the
# crates they need (navi build --part): the same programs as one after
# another (-a: built again, not taken from the cache); two programs'
# errors, each once, in order.
mkdir -p "$pj/kit-j1"
pr kit build -a -j 1 > /dev/null && cp "$k"/target/kit* "$k"/target/hello* "$k"/target/tool* "$pj/kit-j1/" || p_fail "build -j 1"
pr kit build -a > /dev/null || p_fail "build at once"
for b in kit hello tool; do
	for f in "$pj/kit-j1/$b" "$pj/kit-j1/$b.exe"; do [ -f "$f" ] && { cmp -s "$f" "$k/target/$(basename "$f")" || p_fail "$b differs built at once"; }; done
done
cp -R "$k" "$pj/kit3"
printf '\nfn broken() -> i64 {\n    "x"\n}\n' >> "$pj/kit3/src/bin/hello.navi"
printf '\nfn broken() -> i64 {\n    "y"\n}\n' >> "$pj/kit3/src/bin/tool/main.navi"
r=$(pr kit3 build) || true
[ "$(echo "$r" | sed -E 's#^.*/(src/bin/[^:]*):.*#\1#' | tr '\n' '|')" = "src/bin/hello.navi|src/bin/tool/main.navi|" ] || p_fail "errors of targets built at once: $r"
# A workspace's default-members and [workspace.package]
# (tests/packages/wsinherit): the root builds and runs app alone, which
# takes the workspace's version and authors; -p extra its own; a key
# inherited that the workspace does not give is an error.
cp -R tests/packages/wsinherit "$pj/"
pr wsinherit build > /dev/null || p_fail "build at a root with default-members: $(pr wsinherit build)"
[ -f "$pj/wsinherit/target/app" ] || [ -f "$pj/wsinherit/target/app.exe" ] || p_fail "default-members: no target/app"
[ -f "$pj/wsinherit/target/extra" ] || [ -f "$pj/wsinherit/target/extra.exe" ] && p_fail "default-members: extra was built"
[ "$(pr wsinherit run)" = "app 2.1.0 Navi, Contributors" ] || p_fail "[workspace.package]: $(pr wsinherit run)"
[ "$(pr wsinherit run -p extra)" = "extra 0.1.0" ] || p_fail "-p a member that is not a default: $(pr wsinherit run -p extra)"
printf 'description.workspace = true\n' >> "$pj/wsinherit/app/navi.toml"
case "$(pr wsinherit build)" in *"description.workspace = true, but"*"has no description in [workspace.package]"*) ;; *) p_fail "a key the workspace does not give: $(pr wsinherit build)" ;; esac
# include_str (tests/packages/incl): the library's file (in a generic
# function too, which the program compiles from the library's export data)
# and the program's; a change to either is seen by the next run (the
# crates' cache keys hash the files their source names).
cp -R tests/packages/incl "$pj/"
[ "$(pr incl run)" = "v1 hello hello/1" ] || p_fail "include_str: $(pr incl run)"
printf 'v2\n' > "$pj/incl/src/banner.txt"
[ "$(pr incl run)" = "v2 hello hello/1" ] || p_fail "a program's included file changed: $(pr incl run)"
printf 'bye\n' > "$pj/incl/src/msg.txt"
[ "$(pr incl run)" = "v2 bye bye/1" ] || p_fail "a library's included file changed: $(pr incl run)"
# A build script (tests/packages/gen's build.navi, with a
# build-dependency): it makes a module the library declares with
# #[path = "$OUT_DIR/..."] and a file the program includes; it runs again
# only when what it said it reads changes (input.txt, GEN_EXTRA, GEN_FAIL),
# and its warning shows when it runs; a failure shows its output.
cp -R tests/packages/gen tests/packages/genhelp "$pj/"
r=$(pr gen run)
[ "$(echo "$r" | tail -1)" = "7 0 gen 0.3.0 true" ] || p_fail "a build script's output: $r"
case "$r" in *"warning: gen (build.navi): generated N = 7"*) ;; *) p_fail "a build script's warning: $r" ;; esac
echo note > "$pj/gen/notes.txt"
r=$(pr gen run)
[ "$r" = "7 0 gen 0.3.0 true" ] || p_fail "a build script ran again for a file it does not read: $r"
echo 9 > "$pj/gen/input.txt"
r=$(pr gen run)
case "$r" in *"generated N = 9"*"9 0 gen 0.3.0 true") ;; *) p_fail "a build script's input changed: $r" ;; esac
[ "$(GEN_EXTRA=5 pr gen run | tail -1)" = "9 5 gen 0.3.0 true" ] || p_fail "a build script's variable changed"
case "$(GEN_FAIL=1 pr gen run)" in *"build.navi failed"*"asked to fail"*) ;; *) p_fail "a build script failing: $(GEN_FAIL=1 pr gen run)" ;; esac
pr gen test > /dev/null || p_fail "navi test with a build script: $(pr gen test)"
# The same package elsewhere uses the library compiled for the first (the
# key, the export data and the symbols name the output $OUT_DIR/..., not
# where it is).
mkdir -p "$pj/elsewhere" && cp -R tests/packages/gen tests/packages/genhelp "$pj/elsewhere/"
r=$(pr elsewhere/gen run)
[ "$(echo "$r" | tail -1)" = "7 0 gen 0.3.0 true" ] || p_fail "a build script's package elsewhere: $r"
# #[path] to a module outside src/ (tests/packages/pathmod), which
# declares one beside it: a change to either is seen (the library's cache
# key hashes them).
cp -R tests/packages/pathmod "$pj/"
[ "$(pr pathmod run)" = "hello world" ] || p_fail "#[path] outside src/: $(pr pathmod run)"
printf 'pub mod inner;\n\npub fn hello() -> &str {\n    "hi"\n}\n' > "$pj/pathmod/shared/greet.navi"
printf 'pub fn who() -> &str {\n    "there"\n}\n' > "$pj/pathmod/shared/inner.navi"
[ "$(pr pathmod run)" = "hi there" ] || p_fail "#[path] modules changed: $(pr pathmod run)"
# Read-only static data (docs/staticdata.md, part 3): in
# tests/run/static_data.navi a static of strings, one pointing to another
# static and a &dyn are read-only (DATA_CONST, not scanned); a Mutex, one
# with an object of its own and a static mut are not.
for s in NAMES:read-only SOME:read-only SHOWN:read-only GREETING:read-only BOXED:written COUNTER:written; do
	n=${s%%:*}
	l=$(NAVI_CACHE=off "$navi" test --no-run -d staticdata=$n tests/run/static_data.navi 2>&1 | grep "^staticdata $n: data" | grep -v "objects$" | head -1)
	case "$s:$l" in *:read-only:*read-only) ;; *:written:) ;; *) p_fail "read-only data: $n: $l" ;; esac
done
# Small functions' bodies are in a library's export data
# (tests/packages/smallfn): a program's statics calling them are data, one
# calling an #[inline(never)] function is left to its initializer.
cp -R tests/packages/smallfn "$pj/"
[ "$(pr smallfn run)" = "abc 6 42" ] || p_fail "statics calling a library's small functions: $(pr smallfn run)"
# (A cache of its own: the library compiled alone, read from its export
# data; without a cache everything is compiled together, every body there.)
r=$(cd "$pj/smallfn" && NAVI_CACHE="$tmp/smallfn-cache" "$navi" build -d staticdata= 2>&1)
for w in "CFG: data" "LOCK: data" "OPAQUE: code"; do
	echo "$r" | grep -q "^staticdata $w" || p_fail "statics calling a library's small functions: no $w in $(echo "$r" | grep -E 'staticdata (CFG|LOCK|OPAQUE):')"
done
[ "$p_ok" = 1 ] && echo "ok   projects"
# The linker keeps a vtable's method only if something calls it through
# dyn (crate::merge, as Go's): the string only the uncalled method uses is
# left out (and kept with -d nostrip); the called one works.
dy=$tmp/dyn
mkdir -p "$dy"
printf 'trait T { fn used(&self) -> i32; fn unused(&self) -> String; }\nstruct S;\nimpl T for S {\n    fn used(&self) -> i32 { 42 }\n    fn unused(&self) -> String { "navi-unused-dyn-method".to_string() }\n}\nfn main() {\n    let t: &dyn T = &S;\n    println(`${t.used()}`);\n}\n' > "$dy/d.navi"
case "$(uname -s)" in MINGW* | MSYS* | CYGWIN*) dx=.exe ;; *) dx= ;; esac
(cd "$dy" && "$navi" build -o d$dx d.navi 2>/dev/null && "$navi" build -d nostrip -o dk$dx d.navi 2>/dev/null)
if [ "$("$dy/d$dx" | tr -d '\r')" = 42 ] && ! grep -q navi-unused-dyn-method "$dy/d$dx" && grep -q navi-unused-dyn-method "$dy/dk$dx"; then
	echo "ok   dyn methods nothing calls left out"
else
	echo "FAIL dyn methods nothing calls left out"; fail=1
fi
# std's doctests: the examples in its documentation, each a test.
set +e
r=$("$navi" test --doc lib/std 2>&1); c=$?
set -e
if [ "$c" = 0 ]; then echo "ok   std doctests ($(echo "$r" | grep -E '^[0-9]+ passed' | tail -1))"; else echo "FAIL std doctests"; echo "$r" | grep -E -A6 '^(--- )?FAIL|test timed out' | head -24; echo "$r" | grep -v '^ok ' | grep -v '^warning' | tail -30; fail=1; fi
# navi doc (docs/doc.md): a library's pages and std's, links in them, a
# warning for a link naming nothing; its doctests (run, should_panic,
# no_run, compile_fail, fn main).
dd=$tmp/doc
rm -rf "$dd" && cp -R "$root/tests/doc/geo" "$dd"
d_ok=1
d_fail() { echo "FAIL navi doc: $*"; d_ok=0; fail=1; }
set +e
r=$(cd "$dd" && "$navi" doc 2>&1); c=$?
set -e
[ "$c" = 0 ] || d_fail "exit $c: $r"
case "$r" in *'unresolved link to `missing`'*) ;; *) d_fail "no warning for [missing]: $r" ;; esac
case "$r" in *'unresolved link to `u8`'*) d_fail "warned about std: $r" ;; esac
for f in index.html search-index.js static/main.js geo/index.html geo/struct.Point.html geo/enum.Shape.html geo/trait.Area.html geo/fn.origin.html geo/util/index.html geo/util/fn.helper.html std/index.html std/vec/struct.Vec.html std/primitive.str.html; do
	[ -f "$dd/target/doc/$f" ] || d_fail "no $f"
done
grep -q 'href="../geo/struct.Point.html#method.new"' "$dd/target/doc/geo/struct.Point.html" || d_fail "intra-doc link to Point::new"
grep -q 'href="../geo/fn.origin.html"' "$dd/target/doc/geo/struct.Point.html" || d_fail "intra-doc link to origin"
grep -q 'href="../std/vec/struct.Vec.html"' "$dd/target/doc/geo/type.Points.html" || d_fail "a std type in a declaration"
grep -q 'impl.*Area.*for.*Shape' "$dd/target/doc/geo/trait.Area.html" || d_fail "implementors"
grep -q '/\* private fields \*/' "$dd/target/doc/geo/struct.Point.html" || d_fail "private fields"
grep -q '"dist","method","geo::Point"' "$dd/target/doc/search-index.js" || d_fail "search index"
grep -q 'href="../../std/primitive.f64.html"' "$dd/target/doc/geo/util/fn.helper.html" || d_fail "link to a primitive"
grep -q 'href="../../std/primitive.str.html#method.len"' "$dd/target/doc/geo/util/fn.helper.html" || d_fail "link to a primitive's method"
grep -q 'href="../../geo/index.html#examples"' "$dd/target/doc/geo/util/fn.helper.html" || d_fail "path#fragment link"
grep -q 'Its own docs' "$dd/target/doc/geo/util/inner/index.html" && ! grep -q 'Helpers' "$dd/target/doc/geo/util/inner/index.html" || d_fail "an inline module's docs"
[ -f "$dd/target/doc/std/cli/derive/derive.Parser.html" ] || d_fail "a derive macro's page"
set +e
r=$(cd "$dd" && "$navi" test 2>&1); c=$?
set -e
[ "$c" = 0 ] || d_fail "doctests: exit $c: $r"
case "$r" in *"Doc-tests geo"*"4 passed, 0 failed"*"Point::new (line 41) - compile fail"*) ;; *) d_fail "doctests: $r" ;; esac
[ "$d_ok" = 1 ] && echo "ok   navi doc"
exit $fail
