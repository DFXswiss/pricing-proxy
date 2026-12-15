# OpenResty base: 1.27.1.2 with the nginx 1.27.1 security backports

The `Dockerfile` builds OpenResty 1.27.1.2 from the official tarball and
applies, on top of its bundled nginx 1.27.1, every nginx security patch that
OpenResty added for nginx 1.27.1 after the 1.27.1.2 release, up to and
including commit
[`290d8745`](https://github.com/openresty/openresty/commit/290d8745a6d05dc55ec571e9c4552fa0aeb18021)
("bugfix: backport nginx 1.31.10 and 1.31.11 security fixes to 1.27.1").
OpenResty has not released a tarball or image with these fixes yet.

To-do: switch back to the official `openresty/openresty` image, pinned by its
index digest, once OpenResty publishes 1.31.11.1 or a fixed 1.27.1.x.

## Files

| File | What |
|---|---|
| `patches/nginx-1.27.1-CVE-*.patch` | 44 nginx patches, byte-identical to `patches/nginx/1.27.1/<name>` of openresty/openresty at `290d8745a6d05dc55ec571e9c4552fa0aeb18021` |
| `patches/openssl-3.5.5-sess_set_get_cb_yield.patch` | OpenSSL patch the official image applies, byte-identical to `patches/openssl-3.5.5-sess_set_get_cb_yield.patch` at the same commit (docker-openresty fetches it from `master` without a checksum; here it is pinned) |
| `patches/series` | Order in which the nginx patches are applied: the order of upstream `util/mirror-tarballs` |
| `patches/SHA256SUMS` | Checked by the build (`sha256sum -c`) before anything is applied |
| `verify-upstream.sh` | CI check: checksums, byte-identity with upstream at the pinned commit, completeness of the set and the order of `series` |

The image carries the list as `/usr/local/openresty/PATCHES` and the checksums
as `/usr/local/openresty/PATCHES.sha256`; `openresty -v` prints
`openresty/1.27.1.2 (dfx-290d8745)`.

## Sources and checksums

| Source | Version | SHA-256 | How the checksum was checked |
|---|---|---|---|
| `https://openresty.org/download/openresty-1.27.1.2.tar.gz` | 1.27.1.2 | `74f076f7e364b2a99a6c5f9bb531c27610c78985abe956b442b192a2295f7548` | PGP signature `openresty-1.27.1.2.tar.gz.asc` from openresty.org: good signature of key `2545 1EB0 8846 0026 195B D62C B550 E09E A0E9 8066` (Yichun Zhang, the OpenResty release key) |
| `https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz` | 3.5.10 | `809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03` | Equals the release's `.sha256` asset |
| `https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.49/pcre2-10.49.tar.gz` | 10.49 | `929f0b20e62879252a15886b06c89f1edef61a363cbd5826fb041080a5e557ae` | Same value as `RESTY_PCRE_SHA256` of docker-openresty |
| `alpine:3.22.8` | 3.22.8 | index `sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f` | Multi-arch index digest from the Docker Hub registry |

The build follows `alpine/Dockerfile` of openresty/docker-openresty at
[`5f716bf0`](https://github.com/openresty/docker-openresty/blob/5f716bf089a543244c7444e8332f238f7e4d4428/alpine/Dockerfile):
same configure options, LuaJIT flags, OpenSSL and PCRE2 build options, the
OpenSSL and PCRE2 versions of that commit, and the same runtime packages.
Differences: two stages (no compiler in the final image), every download
checked against a pinned SHA-256, the vendored patches, `--build=dfx-290d8745`,
and Alpine 3.22 (the Alpine minor of the official
`openresty/openresty:1.27.1.2-alpine` image) instead of 3.25.

## Which patches, and why

Compared: the nginx patch sequence `util/mirror-tarballs` applies for nginx
1.27.1 at tag `v1.27.1.2` (35 patches, all already applied in the official
tarball's `bundle/nginx-1.27.1`) and at `290d8745` (85 patches). Every patch of
the 1.27.1.2 sequence is unchanged at `290d8745`. The 50 new ones:

Included, 44 security patches, in upstream order:

| Upstream commit | Patches |
|---|---|
| `0ddd3ba`, `c780955`, `063dc6b` (2026-03-25, nginx 1.29.7 advisories) | CVE-2026-1642, -27651, -27784, -28753, -28755, -32647, -27654 |
| `ee60fb9` (2026-05-14, nginx 1.31.0) | CVE-2026-40460, -40701, -42934, -42945, -42946 |
| `61936bb` (2026-06-04) | CVE-max-headers (the `max_headers` limit of nginx 1.29.8, applied by upstream inside the security block) and CVE-2026-9256 |
| `ef42e5a` (2026-06) | CVE-2026-42055, -48142 |
| `4eb3c73` (2026-08, nginx 1.31.3) | CVE-2026-42533-1 … -5, -56434, -60005 |
| `730f20b` (2026-10, nginx 1.31.7) | CVE-2026-15176, -93479, -95101, -97629, -97205 |
| `8f1a374` (2026-11, nginx 1.31.9) | CVE-2026-123634, -123007, -121810, -123633, -118899, -113425, -125283, -120967, -123640 |
| `290d8745` (2026-12, nginx 1.31.10 / 1.31.11) | CVE-2026-132779, -137663, -141128, -141132, -141133, -141135, -141138 |

Not applied for 1.27.1 by upstream either: CVE-2026-42926 (gated to nginx ≥
1.29.4). CVE-2025-23419 is already in the 1.27.1.2 tarball. The dependencies
upstream documents (CVE-2026-93479 needs CVE-2026-42533-1 … -5;
CVE-2026-125283 applies after CVE-2026-42533-4) are all inside this set.

Excluded, 6 non-security patches; the image keeps the behaviour of the
official 1.27.1.2 image here:

| Patch | Upstream commit | Reason |
|---|---|---|
| `proxy_ssl_verify_cb_yield` | `d08b0f1` feature | Support for the new `proxy_ssl_verify_by_lua*` directives; needs a newer lua-nginx-module than 1.27.1.2 bundles |
| `balancer_pool_max_retry` | `5363dfe` | Bug fix for the Lua balancer's keepalive pool retries; not applied in 1.27.1.2 (a script bug, fixed later); pricing-proxy uses no Lua balancer |
| `initialize_quic_transport_id_variable` | `5c1ff18` | QUIC variable fix; pricing-proxy has no QUIC/HTTP/3 listener |
| `stream_proxy_protocol_v2` (+ hardening `5c56ad2`) | `5fdebe7` feature | New stream feature; the hardening only concerns that feature |
| `quic_ssl_lua_yield` | `7adc4f8`, `be963be` | HTTP/3 TLS Lua yield; no HTTP/3 listener, needs a newer lua-nginx-module |
| `http2_subreq_error_wakeup` | `59b53fe`, `c4c5f8c` | HTTP/2 Lua subrequest fix; pricing-proxy serves HTTP/1.1 only |

`5c1ff18` ("Refresh nginx patch set") changes no nginx 1.27.1 patch the
tarball contains; it removes obsolete patches of other versions and enables
`initialize_quic_transport_id_variable` (excluded above).

## Clean application

All 44 patches apply to `bundle/nginx-1.27.1` of the official tarball with
`patch -p1 --fuzz=0`, without rejects. Line offsets occur because upstream
applies them before five OpenResty patches (`upstream_timeout_fields`,
`safe_resolver_ipv6_option`, `socket_cloexec`, `reuseport_close_unused_fds`,
`proc_exit_handler`) that the tarball already contains. Proof that the
offsets change nothing: vanilla nginx 1.27.1
(`3c4da19677e2d70d9affd752ceddc0cc7304a4e66c207491e797f9541ac1ee63`) plus the
upstream sequence of `290d8745` (without the six excluded patches) gives
source files byte-identical to the tarball's bundle plus these 44 patches.
Only `docs/html` differs; those pages are not compiled.

## Re-check against upstream

```bash
bash openresty/verify-upstream.sh
```
