# syntax=docker/dockerfile:1
# The cache mounts live in the builder, never in the image: when a layer has to be rebuilt, downloads
# and compiled crates are reused. `docker builder prune` clears them.
FROM fedora:45 AS base
RUN echo -e 'install_weak_deps=False\nmax_parallel_downloads=10\nkeepcache=1' >> /etc/dnf/dnf.conf

# ---- opencode, ponytail, Playwright MCP, pnpm ----
FROM base AS node
ARG TARGETARCH
RUN --mount=type=cache,id=dnf-node-$TARGETARCH,target=/var/cache/libdnf5 \
    dnf -y install nodejs26 nodejs26-npm nodejs26-bin nodejs26-npm-bin
WORKDIR /opt/agent
COPY build/npm/ ./
# Exact versions + sha512 from the lockfile, no install scripts run, registry signatures and provenance checked.
RUN --mount=type=cache,id=npm-$TARGETARCH,target=/root/.npm \
    npm ci --ignore-scripts --no-fund --no-audit && npm audit signatures
# Skipping opencode's postinstall also avoids it picking an AVX2-only binary from the build machine's CPU.
RUN case $(uname -m) in x86_64) p=linux-x64-baseline;; aarch64) p=linux-arm64;; *) echo "unsupported arch"; exit 1;; esac \
 && mv node_modules/@opencode/cli-$p/bin/opencode ./opencode && rm -rf node_modules/@opencode
# pnpm is a native program since v11: what its skipped install script would have put in place.
RUN case $(uname -m) in x86_64) p=x64;; aarch64) p=arm64;; esac \
 && mv node_modules/@pnpm/exe.linux-$p/pnpm ./pnpm && rm -rf node_modules/@pnpm node_modules/pnpm && ./pnpm --version

# ---- Rust tools, compiled from source ----
FROM base AS rust
ARG TARGETARCH
RUN --mount=type=cache,id=dnf-rust-$TARGETARCH,target=/var/cache/libdnf5 \
    dnf -y install cargo gcc gcc-c++ make
ENV CARGO_TARGET_DIR=/target
RUN --mount=type=cache,id=cargo-$TARGETARCH,target=/root/.cargo/registry \
    --mount=type=cache,id=target-$TARGETARCH,target=/target \
    cargo install --locked --root /out ast-grep@0.51.4 sd@1.0.0

# ---- Prebuilt tools that Fedora does not package (Bun) or packages too old (Zig), pinned by hash ----
FROM base AS dist
RUN dnf -y install unzip xz
RUN case $(uname -m) in \
      x86_64) a=x64-baseline h=95e57eecbe15d4570b0353bad0e9eee33656c8a4e533aee867781adbe2da701d;; \
      aarch64) a=aarch64 h=24f0230bcb70747cf48920197a22ba4e057d67636381a3a764b6a77f7062f159;; esac \
 && curl -fsSLo /tmp/bun.zip https://github.com/oven-sh/bun/releases/download/bun-v1.5.0/bun-linux-$a.zip \
 && echo "$h  /tmp/bun.zip" | sha256sum -c && mkdir -p /out/bin && unzip -qj /tmp/bun.zip -d /out/bin && ln -s bun /out/bin/bunx
RUN case $(uname -m) in \
      x86_64) h=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a;; \
      aarch64) h=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795;; esac \
 && curl -fsSLo /tmp/zig.txz https://ziglang.org/download/0.17.1/zig-$(uname -m)-linux-0.17.1.tar.xz \
 && echo "$h  /tmp/zig.txz" | sha256sum -c && mkdir /out/zig && tar xJf /tmp/zig.txz -C /out/zig --strip-components 1 --no-same-owner

# ---- Final image ----
FROM base
ARG TARGETARCH
RUN --mount=type=cache,id=dnf-final-$TARGETARCH,target=/var/cache/libdnf5 dnf -y install \
      openssh-server openssh-clients xorg-x11-xauth tini tmux \
      git git-lfs gh git-delta difftastic \
      nodejs26 nodejs26-npm nodejs26-bin nodejs26-npm-bin python3 python3-devel python3-pip uv ruff \
      golang gopls golangci-lint \
      gcc gcc-c++ clang clang-tools-extra lld llvm compiler-rt mold make cmake ninja-build meson autoconf automake libtool \
      pkgconf-pkg-config bison flex gettext patch ccache bear nasm cppcheck \
      libasan libubsan libtsan liblsan glibc-static libstdc++-static \
      rust cargo clippy rustfmt rust-src rust-analyzer \
      openssl-devel zlib-devel libffi-devel sqlite-devel ncurses-devel readline-devel libcurl-devel bzip2-devel xz-devel \
      libzstd-devel libuuid-devel \
      gdb lldb valgrind strace ltrace binutils elfutils patchelf util-linux xxd hexyl \
      docker-cli docker-compose docker-buildx \
      chromium liberation-fonts dejavu-sans-fonts google-noto-color-emoji-fonts \
      emacs-nw vim-enhanced nano less man-db curl /usr/bin/wget rsync socat nmap-ncat iproute bind-utils \
      ripgrep fd-find fzf jq yq bat tree hyperfine tokei tree-sitter-cli ctags ShellCheck shfmt hadolint yamllint just entr sqlite \
      file which diffutils findutils procps-ng unzip zip xz zstd bzip2 glibc-langpack-en

COPY --from=rust /out/bin/ /usr/local/bin/
COPY --from=dist /out/bin/ /usr/local/bin/
COPY --from=dist /out/zig /opt/zig
COPY --from=node /opt/agent /opt/agent
COPY build/rootfs/ /

# On Linux hosts, build with your own ids so the bind mount on the home directory is writable.
ARG UID=1000
ARG GID=1000
RUN ln -s /opt/agent/opencode /opt/agent/pnpm /opt/zig/zig /usr/local/bin/ \
 && (getent group $GID || groupadd -g $GID agent) && useradd -m -u $UID -g $GID -p '*' agent \
 # What the entrypoint writes at each start: ssh keys and git identity.
 && install -d -m 700 -o $UID -g $GID /etc/agent /home/agent/.local \
 # The daemon's volume for client certificates. Whichever container creates it must leave it writable by the daemon.
 && install -d -m 1777 /certs/client \
 # gdb: docker's seccomp profile forbids turning ASLR off, so don't try.
 && echo 'set disable-randomization off' >> /etc/gdbinit

# docker talks to the rootless daemon of the `docker` service, which shares this container's network.
ENV LANG=C.UTF-8 OPENCODE_DISABLE_MODELS_FETCH=1 \
    DOCKER_HOST=tcp://127.0.0.1:2376 DOCKER_TLS_VERIFY=1 DOCKER_CERT_PATH=/certs/client
USER agent
WORKDIR /home/agent
VOLUME ["/home/agent", "/home/agent/.local"]
EXPOSE 2222
ENTRYPOINT ["tini", "--", "entrypoint"]
