"""Test-only mock of CoinGecko Pro, GeckoTerminal and the Telegram Bot API.

The smoke test (test/smoke.sh) starts this in a container on the same Docker
network as the proxy, with the network aliases pro-api.coingecko.com,
api.geckoterminal.com and api.telegram.org. The proxy resolves those names
through Docker's DNS (127.0.0.11, the resolver of nginx.conf), so the
production configuration reaches this mock unchanged. The upstream is picked
by the Host header the proxy sends.

Port 443: TLS with a throw-away self-signed certificate (the proxy does not
verify upstream certificates). Port 8000: plain HTTP control API for the test:
  GET  /__state          counters, recorded API keys and Telegram messages
  GET  /__mode?outage=X  X = off | 500 | timeout  (all CoinGecko/GeckoTerminal data paths)
  GET  /__mode?quota=P   used percentage the /api/v3/key probe reports
Standard library only.
"""

import json
import ssl
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

LOCK = threading.Lock()
STATE = {
    "hits": {},  # "<host> <path>?<query>" -> count
    "cg_keys": [],  # x-cg-pro-api-key values seen
    "gt_key_headers": 0,  # GeckoTerminal requests that carried an API key header
    "telegram": [],  # {"token", "body"}
}
MODE = {"outage": "off", "quota": 85.0}

PRICES = {"eur": 0.9, "usd": 1.0, "chf": 0.8, "btc": 0.00001}


def price(coin, vs):
    base = {"bitcoin": 50000.0, "ethereum": 3000.0, "tether": 1.0}.get(coin, 2.0)
    return round(base * PRICES.get(vs, 1.5), 8)


def split(raw):
    return [t.strip().lower() for t in (raw or "").split(",") if t.strip()]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        sys.stdout.write("mock %s %s\n" % (self.headers.get("Host"), fmt % args))

    def reply(self, status, body, ctype="application/json"):
        data = body if isinstance(body, bytes) else (
            body.encode() if isinstance(body, str) else json.dumps(body).encode())
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    # control API (port 8000)
    def control(self):
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        if url.path == "/__state":
            with LOCK:
                return self.reply(200, {"state": STATE, "mode": MODE})
        if url.path == "/__mode":
            with LOCK:
                if "outage" in q:
                    MODE["outage"] = q["outage"]
                if "quota" in q:
                    MODE["quota"] = float(q["quota"])
                return self.reply(200, MODE)
        return self.reply(404, {"error": "unknown control path"})

    def count(self, host, url):
        key = "%s %s?%s" % (host, url.path, url.query)
        with LOCK:
            STATE["hits"][key] = STATE["hits"].get(key, 0) + 1

    def outage(self):
        mode = MODE["outage"]
        if mode == "500":
            self.reply(500, {"error": "mock outage"})
            return True
        if mode == "timeout":
            time.sleep(12)  # > proxy_read_timeout 8s
            self.reply(200, {"late": True})
            return True
        return False

    def coingecko(self, url, q):
        with LOCK:
            STATE["cg_keys"].append(self.headers.get("x-cg-pro-api-key"))
        path = url.path
        if path == "/api/v3/key":
            credit = 500000
            used = int(credit * MODE["quota"] / 100)
            return self.reply(200, {
                "plan": "MockPlan",
                "rate_limit_request_per_minute": 500,
                "monthly_call_credit": credit,
                "current_total_monthly_calls": used,
                "current_remaining_monthly_calls": credit - used,
            })
        if self.outage():
            return
        if path == "/api/v3/ping":
            return self.reply(200, {"gecko_says": "(V3) To the Moon!"})
        if path == "/api/v3/simple/price":
            ids, vs = split(q.get("ids")), split(q.get("vs_currencies"))
            if "slowcoin" in ids or "slowpair" in ids:
                time.sleep(1.5)
            if "errenvelope" in ids:
                return self.reply(200, {"status": {"error_code": 429,
                                                   "error_message": "You've exceeded the Rate Limit."}})
            if "toperror" in ids:
                return self.reply(200, {"error": "coin not found"})
            if "nonjson" in ids:
                return self.reply(200, "<html>challenge</html>", "text/html")
            body = {c: {v: price(c, v) for v in vs} for c in ids if c != "unpriced"}
            return self.reply(200, body)
        if path.startswith("/api/v3/simple/token_price/"):
            addrs, vs = split(q.get("contract_addresses")), split(q.get("vs_currencies"))
            return self.reply(200, {a: {v: price(a, v) for v in vs} for a in addrs})
        return self.reply(404, {"error": "Not Found"})

    def geckoterminal(self, url):
        if self.headers.get("x-cg-pro-api-key") is not None:
            with LOCK:
                STATE["gt_key_headers"] += 1
        if self.outage():
            return
        if url.path == "/api/v2/networks/eth/pools/0xpool":
            return self.reply(200, {"data": {"id": "eth_0xpool", "type": "pool",
                                             "attributes": {"base_token_price_usd": "1.23"}},
                                    "errors": []})
        if url.path == "/api/v2/networks/eth/pools/0xmissing":
            return self.reply(200, {"errors": [{"status": "404", "title": "Not Found"}]})
        return self.reply(404, {"errors": [{"status": "404"}]})

    def telegram(self, url):
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b""
        token = url.path[len("/bot"):].rsplit("/sendMessage", 1)[0] if url.path.startswith("/bot") else None
        try:
            body = json.loads(raw or b"null")
        except ValueError:
            body = raw.decode(errors="replace")
        with LOCK:
            STATE["telegram"].append({"token": token, "method": self.command, "path_ok": url.path.endswith("/sendMessage"), "body": body})
        return self.reply(200, {"ok": True, "result": {"message_id": len(STATE["telegram"])}})

    def handle_any(self):
        if self.server.server_address[1] == 8000:
            return self.control()
        url = urlsplit(self.path)
        q = {k: v[0] for k, v in parse_qs(url.query).items()}
        host = (self.headers.get("Host") or "").split(":")[0]
        self.count(host, url)
        if host == "pro-api.coingecko.com":
            return self.coingecko(url, q)
        if host == "api.geckoterminal.com":
            return self.geckoterminal(url)
        if host == "api.telegram.org":
            return self.telegram(url)
        return self.reply(421, {"error": "unknown host " + host})

    do_GET = handle_any
    do_POST = handle_any


def main():
    tls = ThreadingHTTPServer(("0.0.0.0", 443), Handler)
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain("/certs/cert.pem", "/certs/key.pem")
    tls.socket = ctx.wrap_socket(tls.socket, server_side=True)
    ctl = ThreadingHTTPServer(("0.0.0.0", 8000), Handler)
    threading.Thread(target=tls.serve_forever, daemon=True).start()
    print("mock ready", flush=True)
    ctl.serve_forever()


if __name__ == "__main__":
    main()
