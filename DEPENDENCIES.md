# Dependencies

Every pinned dependency. `python3 tests/deps.py` fails if this table and the real pins differ, and `--latest` looks up newer versions. How to update them: [AGENTS.md](AGENTS.md#updating-the-dependencies).

The pin is in backticks: a version, or the first 12 characters of a commit, after the release it belongs to if there is one. An empty constraint means: take the latest.

| Dependency | Pin | Upstream | Constraint |
| --- | --- | --- | --- |
| **Images and CI** | | | |
| Fedora | `45` | `hub:library/fedora` | Latest stable release, not Rawhide or a beta. Brings Node.js, Python, Go, Rust, GCC, LLVM, Chromium and the Docker CLI: `nodejs26` is a package name in the Dockerfile, and `README.md` and the agent's prompt name the Node.js and Python versions |
| Docker daemon (rootless) | `29.10.2-dind-rootless` | `hub:library/docker` | Not older than Fedora's `docker-cli`. `compose.yaml` also holds its multi-arch digest |
| SearXNG | `2026.12.26-34c191342` | `hub:searxng/searxng` | `compose.yaml` also holds its multi-arch digest |
| actions/checkout | v7.0.1 `3d3c42e5aac5` | `github:actions/checkout` | |
| **Agent, MCP server and skills** | | | |
| opencode | `2.6.7` | `npm:@opencode/cli` | Check that `build/rootfs/etc/opencode` still matches its config schema. `tests/fake_llm.py` calls the MCP tool the way opencode offers it |
| ponytail (skills, plugin) | `5.4.0` | `npm:@dietrichgebert/ponytail` | `opencode.json` loads its `.opencode/plugins` folder |
| Playwright MCP | `0.0.88` | `npm:@playwright/mcp` | Drives Fedora's Chromium, not its own: `opencode.json` holds the flags for that |
| **Development tools** | | | |
| pnpm | `12.31.0` | `npm:pnpm` | The Dockerfile takes the native program out of `@pnpm/exe.linux-*` |
| Bun | `bun-v1.5.0` | `github:oven-sh/bun` | One hash per architecture; on x86-64, the `baseline` build |
| Zig | `0.17.1` | `zig:ziglang.org` | One hash per architecture, the `shasum` in `https://ziglang.org/download/index.json` |
| ast-grep | `0.51.4` | `crates:ast-grep` | |
| sd | `1.0.0` | `crates:sd` | |

Not pinned, on purpose: Fedora's packages, which the weekly CI build refreshes, and the `docker/dockerfile:1` syntax image. Indirect npm dependencies are pinned in the lockfile.
