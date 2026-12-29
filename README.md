# dev-workspace

A Docker workspace for agentic coding. You SSH in and prompt [opencode](https://opencode.ai), which only talks to the inference server you choose, follows the [Ponytail](https://github.com/DietrichGebert/ponytail) rules and checks its own work with the [Playwright MCP](https://github.com/microsoft/playwright-mcp) server and a headless Chromium. The Fedora image ships Node.js, Bun, pnpm, Python 3.15, Go, Rust, Zig and C/C++ toolchains, debuggers, sanitizers and fast CLI tools. The agent has its own rootless Docker daemon to start a database, a cache or anything else. It supports amd64 and arm64 and runs as an unprivileged user with every Linux capability dropped. SSH accepts only your public key.

## Setup

```sh
mkdir -p data    # becomes the home directory in the container
cat > .env <<EOF
SSH_PUBLIC_KEY=$(cat ~/.ssh/id_ed25519.pub)
INFERENCE_SERVER_URL=http://host.docker.internal:8000/v1
GIT_USER_NAME=$(git config user.name)
GIT_USER_EMAIL=$(git config user.email)
GIT_SIGNING_KEY=$(cat ~/.ssh/id_ed25519.pub)
UID=$(id -u)
GID=$(id -g)
EOF
docker compose up -d --build
ssh -A -p 2222 agent@127.0.0.1    # then run: opencode
```

`SSH_PUBLIC_KEY` and `INFERENCE_SERVER_URL` are mandatory. `INFERENCE_SERVER_URL` is an OpenAI-compatible endpoint; `host.docker.internal` is your own machine. To skip the build, use `docker compose pull && docker compose up -d` (on Linux, only if your uid is 1000). If port 2222 is taken, set `SSH_PORT` in `.env`. Run `./tests/test.sh` to check the image.

To open what the agent serves, forward the port: `ssh -A -p 2222 -L 3000:localhost:3000 agent@127.0.0.1`.

### Git

Nothing about git is in the image: the three `GIT_` variables are read at each start, and all are optional.

- `GIT_USER_NAME` and `GIT_USER_EMAIL` are the author of the agent's commits.
- `GIT_SIGNING_KEY` is an SSH **public** key. With it, every commit and tag is signed. Add the same key to your GitHub or GitLab account as a signing key.

No private key enters the container. `ssh -A` forwards your SSH agent, and git asks it to sign commits and to authenticate `git push`; keep working in `tmux`, and a new `ssh -A` connection hands the agent back to it. When you are not connected, the agent can neither sign nor push, and is told to stop there. While you are connected, it can use every key your SSH agent holds: load only the ones it needs, or use an agent that asks before each use.

For HTTPS remotes, run `gh auth login` in the container once; the token stays in `data`.

### Docker

The agent's `docker` and `docker compose` talk to the `docker` service, a rootless daemon of its own: not your machine's. Root in the agent's containers is an unprivileged user of that service, and what they publish with `-p` is on the workspace's localhost. Images and volumes are kept in the `docker-data` volume.

That service is the one place where the capability drop is relaxed: user namespaces need `SETUID`, `SETGID` and no seccomp filter. It is not `--privileged`, and the workspace container itself keeps no capability at all.

On Linux, the agent's containers can only write to bind mounts if `UID` is the default 1000, and the host must allow unprivileged user namespaces. Ubuntu 24.04 and later do not: run `sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0` there, and make it permanent in `/etc/sysctl.d`.

### Web search

On by default: a private [SearXNG](https://docs.searxng.org) runs next to the workspace and passes the agent's queries on to public search engines. opencode's cloud search providers stay blocked. To turn it off, add an empty `WEB_SEARCH_URL=` line to `.env`: the agent no longer sees the tool. Then `docker compose up -d --scale searxng=0` also leaves the server out. To use your own instance, set `WEB_SEARCH_URL` to it; it must allow the `json` format.

### Network isolation

**The container's network is not filtered**, with or without web search: the agent installs packages and pulls images, so it can reach the internet and your local network. If that is too much, put your own firewall around it, and block your local network first (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `169.254.0.0/16`) except for your inference server. On Linux, filter in Docker's [`DOCKER-USER` chain](https://docs.docker.com/engine/network/packet-filtering-firewalls/); with Docker Desktop, run the workspace in a virtual machine and filter there.

### Versions

`latest` is the newest release. To stay on one, set `VERSION=v1.0.0` in `.env`: version tags never change. `edge` follows `main`. [DEPENDENCIES.md](DEPENDENCIES.md) lists what each image is made of.

## License

Released under the [MIT License](LICENSE). The bundled tools keep their own licenses.
