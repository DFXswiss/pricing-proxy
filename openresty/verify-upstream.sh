#!/usr/bin/env bash
# Check the vendored patches in openresty/patches against openresty/openresty
# at the pinned commit:
#   1. SHA256SUMS matches the files;
#   2. every file is byte-identical to upstream;
#   3. `series` holds every nginx 1.27.1 security patch upstream has at that
#      commit (patches/nginx/1.27.1/nginx-1.27.1-CVE-2026-*.patch and
#      -CVE-max-headers.patch), and nothing else;
#   4. `series` has the order in which upstream util/mirror-tarballs applies them.
# Needs git and network access; fetches only the one pinned commit (shallow).
set -euo pipefail

COMMIT=290d8745a6d05dc55ec571e9c4552fa0aeb18021
HERE=$(cd "$(dirname "$0")" && pwd)
P=$HERE/patches
UP=$(mktemp -d)
trap 'rm -rf "$UP"' EXIT
FAILS=0
ok()  { echo "ok   - $*"; }
bad() { FAILS=$((FAILS + 1)); echo "FAIL - $*"; }

(cd "$P" && sha256sum --quiet -c SHA256SUMS) && ok "SHA256SUMS matches the vendored files" || bad "SHA256SUMS"

git -C "$UP" init -q
git -C "$UP" fetch -q --depth 1 https://github.com/openresty/openresty.git "$COMMIT"
[ "$(git -C "$UP" rev-parse FETCH_HEAD)" = "$COMMIT" ] || { echo "fetched wrong commit" >&2; exit 1; }

n=0
while read -r _ f; do
    case "$f" in
        openssl-*) path=patches/$f ;;
        *)         path=patches/nginx/1.27.1/$f ;;
    esac
    if git -C "$UP" show "FETCH_HEAD:$path" | cmp -s - "$P/$f"; then
        n=$((n + 1))
    else
        bad "$f differs from upstream $path"
    fi
done < "$P/SHA256SUMS"
ok "$n vendored files byte-identical to openresty/openresty@${COMMIT:0:8}"

# vendored nginx patches = SHA256SUMS minus the OpenSSL patch
vendored=$(awk '{print $2}' "$P/SHA256SUMS" | grep '^nginx-' | sort)
series=$(grep -v -e '^#' -e '^$' "$P/series")
[ "$(echo "$series" | sort)" = "$vendored" ] && ok "series and SHA256SUMS name the same nginx patches" || bad "series vs SHA256SUMS"

upstream_set=$(git -C "$UP" ls-tree --name-only FETCH_HEAD patches/nginx/1.27.1/ \
    | sed 's#.*/##' | grep -E '^nginx-1\.27\.1-CVE-(2026-[0-9-]+|max-headers)\.patch$' | sort)
[ "$upstream_set" = "$vendored" ] && ok "all $(echo "$upstream_set" | wc -l) upstream nginx 1.27.1 security patches (CVE-2026-*, CVE-max-headers) are vendored" \
    || bad "upstream security patch set differs: $(diff <(echo "$upstream_set") <(echo "$vendored") || true)"

# Order of application in util/mirror-tarballs: literal patch lines and the
# `for cve in …` loops, in file order; keep the names that exist for 1.27.1.
order=$(git -C "$UP" show FETCH_HEAD:util/mirror-tarballs | awk '
    /^[[:space:]]*for cve in / { sub(/^[[:space:]]*for cve in /, ""); sub(/; do.*/, ""); loop = $0; next }
    /^[[:space:]]*patch .*nginx-\$main_ver-CVE-2026-\$cve\.patch/ {
        n = split(loop, a, " "); for (i = 1; i <= n; i++) print "nginx-1.27.1-CVE-2026-" a[i] ".patch"; next }
    /^[[:space:]]*patch .*nginx-\$main_ver-CVE-[A-Za-z0-9-]+\.patch/ {
        match($0, /nginx-\$main_ver-CVE-[A-Za-z0-9-]+\.patch/)
        s = substr($0, RSTART, RLENGTH); sub(/\$main_ver/, "1.27.1", s); print s }' \
    | grep -Fx -f <(echo "$upstream_set"))
[ "$order" = "$series" ] && ok "series has the util/mirror-tarballs order" \
    || bad "series order differs from util/mirror-tarballs: $(diff <(echo "$order") <(echo "$series") || true)"

[ "$FAILS" -eq 0 ] && echo "# vendored patches match upstream" || echo "# $FAILS check(s) failed"
[ "$FAILS" -eq 0 ]
