#!/bin/sh
# The tests of js-wasm32 (docs/wasm.md): tests/run but for what a browser
# has not (files, sockets, processes, C functions, assembly), and
# tests/wasm (std::js, the DOM), each run in a headless browser (navi test
# finds Chrome or Chromium, else Firefox; NAVI_BROWSER names one), and the
# library tests/wasm/export_lib called from JS.
#
#   tools/wasm_test.sh path/to/navi
set -e
navi=${1:-navi}
cd "$(dirname "$0")/.."
skip=" asm c_blocking c_callback c_link c_many_args c_variadic cli cli_more env_c_set env_process fatal fs_ops gc gc_pacer gc_release hpack http http2 http2_abuse http_client_pool http_server_panic http_timeout io_adapters log_builder net net_deadline os panics preempt std_edges tls tls_server traceback unicode_os "
files=""
for f in tests/run/*.navi; do
	n=$(basename "$f" .navi)
	case "$skip" in *" $n "*) continue ;; esac
	files="$files $f"
done
for f in tests/wasm/*.navi; do
	files="$files $f"
done
fail=0
for f in $files; do
	if out=$("$navi" test --target js-wasm32 --timeout 2m "$f" 2>&1); then
		echo "ok   $f ($(echo "$out" | grep -E '^[0-9]+ passed' | tail -1))"
	else
		echo "FAIL $f"
		echo "$out" | grep -v '^ok ' | tail -20
		fail=1
	fi
done
# A library's exports (docs/wasm-bindgen.md): navi build makes the module,
# its JS and TypeScript; test.js calls them in a headless browser (navi
# wasm-page), and the declarations are as expected.
lib=tests/wasm/export_lib
out=$(mktemp -d)
# (navi from the library's directory: a relative path made absolute.)
case "$navi" in
*/*) navi_abs=$(cd "$(dirname "$navi")" && pwd)/$(basename "$navi") ;;
*) navi_abs=$navi ;;
esac
if (cd $lib && "$navi_abs" build --target js-wasm32 -o "$out/export_lib.wasm") >"$out/build.log" 2>&1 &&
	cp $lib/*.js "$out/" && "$navi" wasm-page "$out" test.js >"$out/run.log" 2>&1 &&
	cmp -s "$out/export_lib.d.ts" $lib/expected.d.ts; then
	echo "ok   $lib"
else
	echo "FAIL $lib"
	cat "$out/build.log" "$out/run.log" | tail -20
	diff $lib/expected.d.ts "$out/export_lib.d.ts" | head -20
	fail=1
fi
rm -rf "$out"
exit $fail
