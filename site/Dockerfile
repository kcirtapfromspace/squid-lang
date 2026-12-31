# The website: docker build -f site/Dockerfile .
# Squid builds itself, and then its own site. What runs is the server, the pages, and squidc for /try/.
FROM debian:trixie-slim AS build
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates clang curl libc6-dev libcurl4-openssl-dev libsqlite3-dev xz-utils zlib1g-dev
RUN set -eu; case "$(uname -m)" in \
    aarch64) sum=ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17 ;; \
    x86_64) sum=70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00 ;; esac; \
    name=zig-$(uname -m)-linux-0.16.0; \
    curl -fsSL --retry 3 -o /tmp/zig.tar.xz https://ziglang.org/download/0.16.0/$name.tar.xz; \
    echo "$sum  /tmp/zig.tar.xz" | sha256sum -c -; \
    tar -xJf /tmp/zig.tar.xz -C /opt; ln -s /opt/$name/zig /usr/local/bin/zig
WORKDIR /squid
COPY . .
ENV SQUID_CC=clang
RUN zig build --release=safe && zig-out/bin/squidc run self/pack.sq && zig-out/bin/squidc build self -o /usr/local/bin/squidc
RUN squidc test site && squidc test site/film && SQUIDC=/usr/local/bin/squidc squidc run site -- build && squidc build site -o /srv/server
RUN mkdir -p /srv/code && cp -r site/code/try /srv/code/try && mv site/out /srv/out

FROM debian:trixie-slim
RUN apt-get update && apt-get install -y --no-install-recommends libcurl4t64 zlib1g && rm -rf /var/lib/apt/lists/*
COPY --from=build /usr/local/bin/squidc /usr/local/bin/squidc
COPY --from=build --chown=root:root /srv /srv
WORKDIR /srv
ENV HOST=0.0.0.0 PORT=8080 SQUIDC=/usr/local/bin/squidc HOME=/tmp
USER 65532:65532
EXPOSE 8080
CMD ["/srv/server", "serve"]
