# pricing-proxy image.
#
# The base is OpenResty 1.27.1.2 built from the official sources, with the
# nginx security fixes that OpenResty backported to nginx 1.27.1 after the
# 1.27.1.2 release (openresty/openresty commit 290d8745, see
# openresty/README.md). The build follows the alpine/Dockerfile of
# openresty/docker-openresty at commit 5f716bf089a543244c7444e8332f238f7e4d4428
# (same configure, LuaJIT and PCRE2 options, OpenSSL and PCRE2 built from
# source), with every download pinned by its SHA-256.
#
# To-do: switch back to the official openresty/openresty image, pinned by its
# index digest, once OpenResty publishes 1.31.11.1 or a fixed 1.27.1.x image.

# alpine 3.22 = the Alpine minor of the official openresty/openresty:1.27.1.2-alpine
# image. Multi-arch index digest of the alpine:3.22.8 tag.
ARG ALPINE_IMAGE="alpine:3.22.8@sha256:49340b346798875b5592e5d420241f2f9cfba5f47e62ebb1446a1b34734e898f"

FROM ${ALPINE_IMAGE} AS builder

# https://openresty.org/download/openresty-1.27.1.2.tar.gz, PGP signature
# (.asc) by key 25451EB088460026195BD62CB550E09EA0E98066 checked when pinned.
ARG RESTY_VERSION="1.27.1.2"
ARG RESTY_SHA256="74f076f7e364b2a99a6c5f9bb531c27610c78985abe956b442b192a2295f7548"
# Shown by `openresty -v`; names the upstream backport commit.
ARG RESTY_BUILD_MARKER="dfx-290d8745"

# Versions of docker-openresty master (alpine/Dockerfile at 5f716bf0).
# OpenSSL: checksum from the release's .sha256 file on github.com/openssl.
ARG RESTY_OPENSSL_VERSION="3.5.10"
ARG RESTY_OPENSSL_SHA256="809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03"
ARG RESTY_OPENSSL_PATCH_VERSION="3.5.5"
ARG RESTY_OPENSSL_BUILD_OPTIONS="enable-camellia enable-seed enable-rfc3779 enable-cms enable-md2 enable-rc5 \
        enable-weak-ssl-ciphers enable-ssl3 enable-ssl3-method enable-md2 enable-ktls enable-fips \
        "
ARG RESTY_PCRE_VERSION="10.49"
ARG RESTY_PCRE_SHA256="929f0b20e62879252a15886b06c89f1edef61a363cbd5826fb041080a5e557ae"
ARG RESTY_PCRE_BUILD_OPTIONS="--enable-jit --enable-pcre2grep-jit --disable-bsr-anycrlf --disable-coverage --disable-ebcdic --disable-fuzz-support \
    --disable-jit-sealloc --disable-never-backslash-C --enable-newline-is-lf --enable-pcre2-8 --enable-pcre2-16 --enable-pcre2-32 \
    --enable-pcre2grep-callout --enable-pcre2grep-callout-fork --disable-pcre2grep-libbz2 --disable-pcre2grep-libz --disable-pcre2test-libedit \
    --enable-percent-zt --disable-rebuild-chartables --enable-shared --disable-static --disable-silent-rules --enable-unicode --disable-valgrind \
    "

# Parallel make jobs; empty = number of CPUs of the build.
ARG RESTY_J=""

ARG RESTY_CONFIG_OPTIONS="\
    --with-compat \
    --without-http_rds_json_module \
    --without-http_rds_csv_module \
    --without-lua_rds_parser \
    --without-mail_pop3_module \
    --without-mail_imap_module \
    --without-mail_smtp_module \
    --with-http_addition_module \
    --with-http_auth_request_module \
    --with-http_dav_module \
    --with-http_flv_module \
    --with-http_geoip_module=dynamic \
    --with-http_gunzip_module \
    --with-http_gzip_static_module \
    --with-http_image_filter_module=dynamic \
    --with-http_mp4_module \
    --with-http_random_index_module \
    --with-http_realip_module \
    --with-http_secure_link_module \
    --with-http_slice_module \
    --with-http_ssl_module \
    --with-http_stub_status_module \
    --with-http_sub_module \
    --with-http_v2_module \
    --with-http_v3_module \
    --with-http_xslt_module=dynamic \
    --with-ipv6 \
    --with-mail \
    --with-mail_ssl_module \
    --with-md5-asm \
    --with-sha1-asm \
    --with-stream \
    --with-stream_ssl_module \
    --with-stream_ssl_preread_module \
    --with-threads \
    "
ARG RESTY_LUAJIT_OPTIONS="--with-luajit-xcflags='-DLUAJIT_NUMMODE=2 -DLUAJIT_ENABLE_LUA52COMPAT'"
ARG RESTY_PCRE_OPTIONS="--with-pcre-jit"
ARG _RESTY_CONFIG_DEPS="--with-pcre \
    --with-cc-opt='-DNGX_LUA_ABORT_AT_PANIC -I/usr/local/openresty/pcre2/include -I/usr/local/openresty/openssl3/include' \
    --with-ld-opt='-L/usr/local/openresty/pcre2/lib -L/usr/local/openresty/openssl3/lib -Wl,-rpath,/usr/local/openresty/pcre2/lib:/usr/local/openresty/openssl3/lib' \
    "

RUN apk add --no-cache \
        build-base \
        binutils \
        coreutils \
        curl \
        gd-dev \
        geoip-dev \
        libxslt-dev \
        linux-headers \
        make \
        patch \
        perl-dev \
        readline-dev \
        zlib-dev

COPY openresty/patches/ /tmp/patches/

RUN set -eux \
    && J="${RESTY_J:-$(nproc)}" \
    && cd /tmp/patches \
    && sha256sum -c SHA256SUMS \
    && cd /tmp \
    && curl -fSL "https://github.com/openssl/openssl/releases/download/openssl-${RESTY_OPENSSL_VERSION}/openssl-${RESTY_OPENSSL_VERSION}.tar.gz" \
        -o openssl-${RESTY_OPENSSL_VERSION}.tar.gz \
    && echo "${RESTY_OPENSSL_SHA256}  openssl-${RESTY_OPENSSL_VERSION}.tar.gz" | sha256sum -c - \
    && tar xzf openssl-${RESTY_OPENSSL_VERSION}.tar.gz \
    && cd openssl-${RESTY_OPENSSL_VERSION} \
    && patch -p1 --fuzz=0 --no-backup-if-mismatch < /tmp/patches/openssl-${RESTY_OPENSSL_PATCH_VERSION}-sess_set_get_cb_yield.patch \
    && ./config \
      shared zlib -g \
      --prefix=/usr/local/openresty/openssl3 \
      --libdir=lib \
      -Wl,-rpath,/usr/local/openresty/openssl3/lib \
      ${RESTY_OPENSSL_BUILD_OPTIONS} \
    && make -j${J} \
    && make -j${J} install_sw \
    && cd /tmp \
    && curl -fSL "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-${RESTY_PCRE_VERSION}/pcre2-${RESTY_PCRE_VERSION}.tar.gz" \
        -o pcre2-${RESTY_PCRE_VERSION}.tar.gz \
    && echo "${RESTY_PCRE_SHA256}  pcre2-${RESTY_PCRE_VERSION}.tar.gz" | sha256sum -c - \
    && tar xzf pcre2-${RESTY_PCRE_VERSION}.tar.gz \
    && cd /tmp/pcre2-${RESTY_PCRE_VERSION} \
    && CFLAGS="-g -O3" ./configure \
        --prefix=/usr/local/openresty/pcre2 \
        --libdir=/usr/local/openresty/pcre2/lib \
        ${RESTY_PCRE_BUILD_OPTIONS} \
    && CFLAGS="-g -O3" make -j${J} \
    && CFLAGS="-g -O3" make -j${J} install \
    && cd /tmp \
    && curl -fSL "https://openresty.org/download/openresty-${RESTY_VERSION}.tar.gz" -o openresty-${RESTY_VERSION}.tar.gz \
    && echo "${RESTY_SHA256}  openresty-${RESTY_VERSION}.tar.gz" | sha256sum -c - \
    && tar xzf openresty-${RESTY_VERSION}.tar.gz \
    && cd /tmp/openresty-${RESTY_VERSION}/bundle/nginx-1.27.1 \
    && while read -r p; do \
         case "$p" in ''|'#'*) continue ;; esac; \
         echo "applying $p"; \
         patch -p1 --fuzz=0 --no-backup-if-mismatch < "/tmp/patches/$p" || exit 1; \
       done < /tmp/patches/series \
    && if find . -name '*.rej' -o -name '*.orig' | grep -q .; then echo 'leftover patch files' >&2; exit 1; fi \
    && cd /tmp/openresty-${RESTY_VERSION} \
    && eval ./configure -j${J} --build=${RESTY_BUILD_MARKER} ${_RESTY_CONFIG_DEPS} ${RESTY_CONFIG_OPTIONS} ${RESTY_LUAJIT_OPTIONS} ${RESTY_PCRE_OPTIONS} \
    && make -j${J} \
    && make -j${J} install \
    && { echo "# OpenResty ${RESTY_VERSION} (${RESTY_BUILD_MARKER})"; \
         echo "# nginx 1.27.1 security patches applied on top of the official bundle, in this order."; \
         echo "# Source: https://github.com/openresty/openresty/tree/290d8745a6d05dc55ec571e9c4552fa0aeb18021/patches/nginx/1.27.1"; \
         grep -v -e '^#' -e '^$' /tmp/patches/series; \
         echo "# OpenSSL ${RESTY_OPENSSL_VERSION} patch:"; \
         echo "openssl-${RESTY_OPENSSL_PATCH_VERSION}-sess_set_get_cb_yield.patch"; \
       } > /usr/local/openresty/PATCHES \
    && cp /tmp/patches/SHA256SUMS /usr/local/openresty/PATCHES.sha256 \
    && rm -rf /tmp/*

# ─── runtime ───────────────────────────────────────────────────────────
FROM ${ALPINE_IMAGE}

ARG RESTY_VERSION="1.27.1.2"
ARG RESTY_BUILD_MARKER="dfx-290d8745"
LABEL resty_version="${RESTY_VERSION}" \
      resty_build="${RESTY_BUILD_MARKER}" \
      resty_patches_upstream="https://github.com/openresty/openresty/commit/290d8745a6d05dc55ec571e9c4552fa0aeb18021" \
      resty_dockerfile_upstream="https://github.com/openresty/docker-openresty/blob/5f716bf089a543244c7444e8332f238f7e4d4428/alpine/Dockerfile"

# Same runtime packages as the official alpine image.
RUN apk add --no-cache \
        gd \
        geoip \
        libgcc \
        libxslt \
        tzdata \
        zlib \
    && apk add --no-cache --upgrade ca-certificates-bundle

COPY --from=builder /usr/local/openresty /usr/local/openresty

RUN mkdir -p /var/run/openresty /etc/nginx/conf.d \
    && ln -sf /dev/stdout /usr/local/openresty/nginx/logs/access.log \
    && ln -sf /dev/stderr /usr/local/openresty/nginx/logs/error.log

ENV PATH=$PATH:/usr/local/openresty/luajit/bin:/usr/local/openresty/nginx/sbin:/usr/local/openresty/bin

# nginx top-level config (env passthrough, shared dicts, resolver with ipv6=off)
COPY nginx.conf   /usr/local/openresty/nginx/conf/nginx.conf
# server block: public /<upstream>/ locations + internal /_internal/<upstream>/ proxy_pass targets
COPY pricing.conf /etc/nginx/conf.d/default.conf
# request handler: cache → coalescing lock → upstream → JSON validate → cache store
COPY proxy.lua    /etc/nginx/lua/proxy.lua
COPY price_pairs.lua /etc/nginx/lua/price_pairs.lua
# background quota monitor: periodic /api/v3/key probe → Telegram alerting
COPY monitor.lua  /etc/nginx/lua/monitor.lua

EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=5s --retries=3 \
    CMD wget -qO- --timeout=3 http://127.0.0.1:8080/health || exit 1

CMD ["/usr/local/openresty/bin/openresty", "-g", "daemon off;"]

# SIGQUIT drains requests cleanly (same as the official image).
STOPSIGNAL SIGQUIT
