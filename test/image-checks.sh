#!/usr/bin/env bash
# agent-resources: cpus=2 memory=4GiB
#
# Static checks of a built pricing-proxy image. Usage: test/image-checks.sh <image>
#   - `openresty -v` / `-V`: version 1.27.1.2 with the build marker, OpenSSL version
#   - `openresty -t` with nginx.conf + pricing.conf as baked into the image
#   - /usr/local/openresty/PATCHES lists exactly openresty/patches/series (+ the OpenSSL patch)
#   - /usr/local/openresty/PATCHES.sha256 equals openresty/patches/SHA256SUMS
#   - price_pairs_test.lua with the image's LuaJIT
set -euo pipefail

IMAGE=${1:?usage: image-checks.sh <image>}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
MARKER=dfx-290d8745
FAILS=0
ok()  { echo "ok   - $*"; }
bad() { FAILS=$((FAILS + 1)); echo "FAIL - $*"; }
run() { docker run --rm "$IMAGE" "$@" 2>&1; }

v=$(run openresty -v)
echo "# $v"
if [ "$v" = "nginx version: openresty/1.27.1.2 ($MARKER)" ]; then ok "openresty -v shows the build marker"; else bad "openresty -v: $v"; fi

V=$(run openresty -V)
echo "$V" | sed 's/^/# /'
if echo "$V" | grep -q "built with OpenSSL 3.5.10 "; then ok "built with OpenSSL 3.5.10"; else bad "OpenSSL version"; fi
if echo "$V" | grep -q -- "--build=$MARKER"; then ok "configure --build marker"; else bad "configure --build marker"; fi
if echo "$V" | grep -q -- "--add-module=../ngx_lua-0.10.28"; then ok "ngx_lua 0.10.28 (as in official 1.27.1.2)"; else bad "ngx_lua version"; fi

t=$(run openresty -t)
echo "$t" | sed 's/^/# /'
if echo "$t" | grep -q "test is successful"; then ok "openresty -t"; else bad "openresty -t"; fi

expected=$( { grep -v -e '^#' -e '^$' "$ROOT/openresty/patches/series"; echo openssl-3.5.5-sess_set_get_cb_yield.patch; } )
actual=$(run cat /usr/local/openresty/PATCHES | grep -v -e '^#' -e '^$')
if [ "$actual" = "$expected" ]; then ok "PATCHES lists the $(echo "$expected" | wc -l) expected patches in order"; else bad "PATCHES differs: $(diff <(echo "$expected") <(echo "$actual") || true)"; fi

if [ "$(run cat /usr/local/openresty/PATCHES.sha256)" = "$(cat "$ROOT/openresty/patches/SHA256SUMS")" ]; then
    ok "PATCHES.sha256 equals openresty/patches/SHA256SUMS"
else
    bad "PATCHES.sha256 differs from openresty/patches/SHA256SUMS"
fi

echo "# $(run luajit -v)"
if docker run --rm -v "$ROOT:/src:ro" -w /src "$IMAGE" luajit price_pairs_test.lua; then
    ok "price_pairs_test.lua (LuaJIT of the image)"
else
    bad "price_pairs_test.lua"
fi

[ "$FAILS" -eq 0 ] && echo "# all image checks passed" || echo "# $FAILS image check(s) failed"
[ "$FAILS" -eq 0 ]
