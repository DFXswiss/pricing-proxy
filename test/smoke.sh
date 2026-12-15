#!/usr/bin/env bash
# agent-resources: cpus=2 memory=4GiB
#
# Runtime smoke test of every path of proxy.lua and monitor.lua against a
# local mock upstream (test/mock_upstream.py). Usage: test/smoke.sh <image>
#
# No production file is changed for the test: the mock joins the proxy's
# Docker network under the names pro-api.coingecko.com, api.geckoterminal.com
# and api.telegram.org, and nginx resolves them through Docker's DNS
# (resolver 127.0.0.11 in nginx.conf). The proxy does not verify upstream
# certificates, so a throw-away self-signed certificate is enough.
#
# Needs docker, curl, jq and openssl on the host. Takes about 90 s: the
# stale path needs the 60 s fresh TTL to run out, and the monitor's first
# timer probe fires 60 s after start.
set -euo pipefail

IMAGE=${1:?usage: smoke.sh <image>}
# python:3.13-alpine, multi-arch index digest
MOCK_IMAGE=${MOCK_IMAGE:-python:3.13-alpine@sha256:b47659d21a60135f52f162f9a9234784dcef99bdbaf6cd57c8486bfd0eddb29d}
HERE=$(cd "$(dirname "$0")" && pwd)
NET=pp-smoke-$$
PROXY=pp-smoke-proxy-$$
MOCK=pp-smoke-mock-$$
P=${SMOKE_PROXY_PORT:-18080}
C=${SMOKE_MOCK_PORT:-18000}
TG_TOKEN=123456:smoke-test-token
TG_CHAT=-1001234567890
CG_KEY=smoke-test-cg-key
WORK=$(mktemp -d)
FAILS=0
PASSES=0

cleanup() {
    if [ "$FAILS" -ne 0 ] || [ -n "${SMOKE_SHOW_LOGS:-}" ]; then
        echo "----- proxy logs -----"; docker logs "$PROXY" 2>&1 | tail -n 200 || true
        echo "----- mock logs -----"; docker logs "$MOCK" 2>&1 | tail -n 100 || true
    fi
    docker rm -f "$PROXY" "$MOCK" >/dev/null 2>&1 || true
    docker network rm "$NET" >/dev/null 2>&1 || true
    rm -rf "$WORK"
}
trap cleanup EXIT

ok()   { PASSES=$((PASSES + 1)); echo "ok   - $*"; }
bad()  { FAILS=$((FAILS + 1)); echo "FAIL - $*"; }
check() { # check <description> <actual> <expected>
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got '$2', expected '$3'"; fi
}

# get <path>: sets STATUS, CACHE, BODY
get() {
    local hdr="$WORK/h" body="$WORK/b"
    STATUS=$(curl -s -o "$body" -D "$hdr" -w '%{http_code}' --max-time 30 "http://127.0.0.1:$P$1" || true)
    CACHE=$(grep -i '^x-cache-status:' "$hdr" | awk '{print $2}' | tr -d '\r' || true)
    BODY=$(cat "$body")
}
state() { curl -fsS "http://127.0.0.1:$C/__state"; }
mode() { curl -fsS "http://127.0.0.1:$C/__mode?$1" >/dev/null; }
hits() { # hits <host> <path?query>
    state | jq -r --arg k "$1 $2" '.state.hits[$k] // 0'
}
hits_prefix() { # sum of hits whose key starts with <host> <path>
    state | jq -r --arg k "$1 $2" '[.state.hits | to_entries[] | select(.key | startswith($k)) | .value] | add // 0'
}
probe() { docker exec "$PROXY" wget -qO- http://127.0.0.1:8080/_internal/quota_probe; }

CG=pro-api.coingecko.com
GT=api.geckoterminal.com

# ─── setup ──────────────────────────────────────────────────────────────
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=mock \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" >/dev/null 2>&1
chmod 644 "$WORK"/*.pem
cp "$HERE/mock_upstream.py" "$WORK/mock.py"
docker network create "$NET" >/dev/null
docker run -d --name "$MOCK" --network "$NET" \
    --network-alias "$CG" --network-alias "$GT" --network-alias api.telegram.org \
    -v "$WORK:/certs:ro" -p "127.0.0.1:$C:8000" \
    "$MOCK_IMAGE" python -u /certs/mock.py >/dev/null
docker run -d --name "$PROXY" --network "$NET" -p "127.0.0.1:$P:8080" \
    -e COINGECKO_API_KEY="$CG_KEY" -e TELEGRAM_BOT_TOKEN="$TG_TOKEN" -e TELEGRAM_CHAT_ID="$TG_CHAT" \
    "$IMAGE" >/dev/null
T_START=$(date +%s)
for _ in $(seq 1 30); do
    if curl -fsS "http://127.0.0.1:$P/health" >/dev/null 2>&1 && state >/dev/null 2>&1; then break; fi
    sleep 1
done
echo "# image: $IMAGE"
docker exec "$PROXY" openresty -v 2>&1 | sed 's/^/# /'

# ─── /health, /quota ────────────────────────────────────────────────────
get /health
check "/health status" "$STATUS" 200
check "/health body" "$BODY" OK
get /quota
check "/quota before any probe" "$STATUS $BODY" "200 {}"

# ─── whole-query cache: MISS then HIT, API key injected ─────────────────
get /coingecko/api/v3/ping
check "ping first call" "$STATUS $CACHE" "200 MISS"
PING_BODY=$BODY
get /coingecko/api/v3/ping
check "ping second call" "$STATUS $CACHE" "200 HIT"
check "ping upstream hits" "$(hits $CG '/api/v3/ping?')" 1
check "CoinGecko key header" "$(state | jq -r '.state.cg_keys | unique | join(",")')" "$CG_KEY"

# ─── shared simple/price quotes ─────────────────────────────────────────
get "/coingecko/api/v3/simple/price?ids=bitcoin&vs_currencies=eur,usd"
check "simple/price pair fill" "$STATUS $CACHE" "200 MISS"
check "simple/price body" "$(echo "$BODY" | jq -c '.bitcoin | {eur, usd}')" '{"eur":45000,"usd":50000}'
get "/coingecko/api/v3/simple/price?ids=bitcoin&vs_currencies=usd"
check "simple/price subset is shared HIT" "$STATUS $CACHE" "200 HIT"
get "/coingecko/api/v3/simple/price?ids=Bitcoin&vs_currencies=USD,eur"
check "simple/price other shape is shared HIT" "$STATUS $CACHE" "200 HIT"
check "simple/price upstream hits" "$(hits $CG '/api/v3/simple/price?ids=bitcoin&vs_currencies=eur,usd')" 1
get "/coingecko/api/v3/simple/price?ids=bitcoin,unpriced&vs_currencies=eur"
check "unpriced id dropped, rest served" "$STATUS $(echo "$BODY" | jq -c .)" '200 {"bitcoin":{"eur":45000}}'

# ─── shared token_price quotes ──────────────────────────────────────────
A=0xaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
B=0xBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB
b=$(echo "$B" | tr 'B' 'b')
get "/coingecko/api/v3/simple/token_price/ethereum?contract_addresses=$A,$B&vs_currencies=usd"
check "token_price fill" "$STATUS $CACHE" "200 MISS"
check "token_price lowercased keys" "$(echo "$BODY" | jq -r 'keys | join(",")')" "$A,$b"
get "/coingecko/api/v3/simple/token_price/ethereum?contract_addresses=$b&vs_currencies=usd"
check "token_price single address is shared HIT" "$STATUS $CACHE" "200 HIT"
check "token_price upstream hits" "$(hits_prefix $CG '/api/v3/simple/token_price/ethereum?')" 1

# ─── ids=usd alias ──────────────────────────────────────────────────────
get "/coingecko/api/v3/simple/price?ids=usd&vs_currencies=eur"
check "usd alias (pair path)" "$STATUS $CACHE $(echo "$BODY" | jq -c .)" '200 MISS {"usd":{"eur":0.9}}'
check "usd alias fetched as tether" "$(hits $CG '/api/v3/simple/price?ids=tether&vs_currencies=eur')" 1
get "/coingecko/api/v3/simple/price?ids=tether&vs_currencies=eur"
check "tether shares the usd quote" "$STATUS $CACHE $(echo "$BODY" | jq -c .)" '200 HIT {"tether":{"eur":0.9}}'
get "/coingecko/api/v3/simple/price?ids=usd,bitcoin&vs_currencies=eur&precision=2"
check "usd alias (whole query)" "$STATUS $CACHE $(echo "$BODY" | jq -r 'keys | join(",")')" "200 MISS bitcoin,usd"
check "usd alias (whole query) upstream ids" \
    "$(state | jq -r '[.state.hits | keys[] | select(contains("precision=2") and contains("tether") and (contains("usd") | not))] | length')" 1
get "/coingecko/api/v3/simple/price?ids=usd,bitcoin&vs_currencies=eur&precision=2"
check "usd alias (whole query) repeat" "$STATUS $CACHE" "200 HIT"
get "/coingecko/api/v3/simple/price?ids=usd,tether&vs_currencies=eur&precision=2"
check "usd alias with tether keeps both keys" "$STATUS $(echo "$BODY" | jq -r 'keys | join(",")')" "200 tether,usd"

# ─── request coalescing lock ────────────────────────────────────────────
coalesce() { # coalesce <n> <path> <upstream key>
    local n=$1 path=$2 i
    for i in $(seq 1 "$n"); do
        curl -s -o /dev/null -D "$WORK/par$i" -w '%{http_code}\n' "http://127.0.0.1:$P$path" > "$WORK/st$i" &
    done
    wait
    local statuses caches
    statuses=$(cat "$WORK"/st* | sort | uniq -c | awk '{print $2"x"$1}' | xargs)
    caches=$(grep -hi '^x-cache-status:' "$WORK"/par* | awk '{print $2}' | tr -d '\r' | sort | uniq -c | awk '{print $2"x"$1}' | xargs)
    rm -f "$WORK"/st* "$WORK"/par*
    echo "$statuses | $caches"
}
r=$(coalesce 10 "/coingecko/api/v3/simple/price?ids=slowcoin&vs_currencies=eur&include_market_cap=true")
check "coalescing (whole query): 10 parallel" "$r" "200x10 | HITx9 MISSx1"
check "coalescing (whole query): one upstream hit" \
    "$(hits $CG '/api/v3/simple/price?ids=slowcoin&vs_currencies=eur&include_market_cap=true')" 1
r=$(coalesce 8 "/coingecko/api/v3/simple/price?ids=slowpair&vs_currencies=chf")
check "coalescing (shared quote): 8 parallel" "$r" "200x8 | HITx7 MISSx1"
check "coalescing (shared quote): one upstream hit" "$(hits $CG '/api/v3/simple/price?ids=slowpair&vs_currencies=chf')" 1

# ─── JSON validation ────────────────────────────────────────────────────
get "/coingecko/api/v3/simple/price?ids=errenvelope&vs_currencies=eur"
check "status.error_message envelope" "$STATUS $(echo "$BODY" | jq -r '.detail' | cut -c1-20)" "502 status.error_message"
get "/coingecko/api/v3/simple/price?ids=errenvelope&vs_currencies=eur"
check "error envelope not cached" "$STATUS $(hits $CG '/api/v3/simple/price?ids=errenvelope&vs_currencies=eur')" "502 2"
get "/coingecko/api/v3/simple/price?ids=toperror&vs_currencies=eur&precision=2"
check "top-level error field" "$STATUS $(echo "$BODY" | jq -r .detail)" "502 top-level error field present"
get "/coingecko/api/v3/simple/price?ids=nonjson&vs_currencies=eur&precision=2"
check "non-JSON body" "$STATUS $(echo "$BODY" | jq -r .detail)" "502 non-JSON body"
get "/coingecko/api/v3/simple/price?ids=nonjson&vs_currencies=eur&precision=2"
check "non-JSON body not cached" "$STATUS $(hits $CG '/api/v3/simple/price?ids=nonjson&vs_currencies=eur&precision=2')" "502 2"
get "/geckoterminal/api/v2/networks/eth/pools/0xmissing"
check "GeckoTerminal errors array" "$STATUS $(echo "$BODY" | jq -r .detail)" "502 top-level errors field present"
get "/coingecko/api/v3/doesnotexist"
check "upstream 404 is 502, not stale" "$STATUS $(echo "$BODY" | jq -r .upstream_status)" "502 404"

# ─── GeckoTerminal ──────────────────────────────────────────────────────
get /geckoterminal/api/v2/networks/eth/pools/0xpool
check "GeckoTerminal first call" "$STATUS $CACHE" "200 MISS"
GT_BODY=$BODY
T_LAST_GOOD=$(date +%s)  # newest good body the stale checks below rely on
get /geckoterminal/api/v2/networks/eth/pools/0xpool
check "GeckoTerminal second call" "$STATUS $CACHE" "200 HIT"
check "GeckoTerminal without API key header" "$(state | jq -r .state.gt_key_headers)" 0

# ─── monitor: quota probe and Telegram alert ────────────────────────────
get /_internal/quota_probe
check "quota probe refused from outside" "$STATUS" 403
check "manual quota probe" "$(probe)" ok
TG=$(state | jq -c '.state.telegram')
check "Telegram: one message" "$(echo "$TG" | jq length)" 1
check "Telegram: bot token in path" "$(echo "$TG" | jq -r '.[0].token')" "$TG_TOKEN"
check "Telegram: POST sendMessage" "$(echo "$TG" | jq -r '"\(.[0].method) \(.[0].path_ok)"')" "POST true"
check "Telegram: chat id" "$(echo "$TG" | jq -r '.[0].body.chat_id')" "$TG_CHAT"
check "Telegram: warning text" "$(echo "$TG" | jq -r '.[0].body.text' | grep -c 'CoinGecko quota WARNING\* — MockPlan plan')" 1
get /quota
check "/quota after warning" "$(echo "$BODY" | jq -c '{last_level, last_pct}')" '{"last_level":1,"last_pct":85}'

# ─── stale after the 60 s fresh TTL ─────────────────────────────────────
wait_until=$((T_START + 63))
[ $((T_LAST_GOOD + 62)) -gt "$wait_until" ] && wait_until=$((T_LAST_GOOD + 62))
now=$(date +%s)
if [ "$now" -lt "$wait_until" ]; then
    echo "# waiting $((wait_until - now)) s for the fresh TTL and the first monitor timer probe"
    sleep $((wait_until - now))
fi
mode outage=500
get /coingecko/api/v3/ping
check "upstream 500 → STALE (whole query)" "$STATUS $CACHE" "200 STALE"
check "STALE body is the last good body" "$BODY" "$PING_BODY"
get "/coingecko/api/v3/simple/price?ids=bitcoin&vs_currencies=eur"
check "upstream 500 → STALE (shared quote)" "$STATUS $CACHE $(echo "$BODY" | jq -c .)" '200 STALE {"bitcoin":{"eur":45000}}'
get "/coingecko/api/v3/simple/price?ids=neverseen&vs_currencies=eur&precision=2"
check "upstream 500 without earlier body → 502" "$STATUS $(echo "$BODY" | jq -r .upstream_status)" "502 500"
mode outage=timeout
get /geckoterminal/api/v2/networks/eth/pools/0xpool
check "upstream timeout → STALE" "$STATUS $CACHE" "200 STALE"
check "STALE GeckoTerminal body" "$BODY" "$GT_BODY"
mode outage=off
get /coingecko/api/v3/ping
check "recovered upstream → MISS" "$STATUS $CACHE" "200 MISS"

# ─── monitor: timer probe, escalation, recovery ─────────────────────────
for _ in $(seq 1 20); do
    [ "$(hits $CG '/api/v3/key?')" -ge 2 ] && break
    sleep 1
done
check "timer probe ran (60 s after start)" "$(hits $CG '/api/v3/key?')" 2
check "same level → no second alert" "$(state | jq '.state.telegram | length')" 1
mode quota=96
probe >/dev/null
check "Telegram: critical" "$(state | jq -r '.state.telegram[1].body.text' | grep -c 'CoinGecko quota CRITICAL')" 1
mode quota=10
probe >/dev/null
check "Telegram: recovery" "$(state | jq -r '.state.telegram[2].body.text' | grep -c 'CoinGecko quota recovered')" 1
get /quota
check "/quota after recovery" "$(echo "$BODY" | jq -c '{last_level, last_pct}')" '{"last_level":0,"last_pct":10}'

# ─── no Lua errors ──────────────────────────────────────────────────────
check "no [error]/[alert]/[crit] besides the expected ones" \
    "$(docker logs "$PROXY" 2>&1 | grep -E '\[(error|alert|crit|emerg)\]' | grep -v -e 'upstream timed out' -e 'access forbidden by rule' -c || true)" 0

echo "# passed: $PASSES, failed: $FAILS"
[ "$FAILS" -eq 0 ]
