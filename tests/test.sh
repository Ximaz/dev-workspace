#!/bin/bash
# Smoke test, everything driven through ssh as a real client would.
# Part 1: the image alone, zero capabilities, no network at all. Part 2: the stack of compose.yaml, for Docker.
# Usage: tests/test.sh [IMAGE]
set -euo pipefail
image=${1:-ghcr.io/ximaz/dev-workspace}
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
ssh-keygen -q -t ed25519 -N '' -f "$tmp/key"
export SSH_PUBLIC_KEY INFERENCE_SERVER_URL=http://127.0.0.1:9000/v1
SSH_PUBLIC_KEY=$(cat "$tmp/key.pub")
compose() { docker compose -p "devtest$$" --env-file /dev/null -f "$here/../compose.yaml" -f "$tmp/override.yaml" "$@"; }
run() { docker run -d --network none --cap-drop ALL --security-opt no-new-privileges --shm-size 1g -e SSH_PUBLIC_KEY -e INFERENCE_SERVER_URL "$@" "$image"; }
c=$(run -e GIT_USER_NAME='Test Operator' -e GIT_USER_EMAIL=op@example.com -e GIT_SIGNING_KEY="$SSH_PUBLIC_KEY")
first=$c
trap 'docker rm -fv $first >/dev/null; [[ ! -f $tmp/override.yaml ]] || compose down -v >/dev/null 2>&1; rm -rf "$tmp" || true' EXIT

fail=0
check() { # name, command
  if out=$(eval "$2" 2>&1); then echo "ok    $1"; else echo "FAIL  $1"; tail -n 15 <<<"$out"; fail=1; fi
}
opts='-p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR'
remote() { docker exec "$c" ssh -n $opts -i /tmp/key agent@127.0.0.1 "$@"; } # -n: opencode run reads stdin until EOF
prepare() { # container: gives it the ssh key and the fake inference server, then waits for sshd
  docker exec -i "$1" sh -c 'umask 077; cat > /tmp/key' < "$tmp/key"
  docker exec -i "$1" sh -c 'cat > /tmp/fake.py' < "$here/fake_llm.py"
  docker exec -d "$1" python3 /tmp/fake.py
  for _ in {1..20}; do docker exec "$1" ssh -n $opts -i /tmp/key agent@127.0.0.1 true 2>/dev/null && break; sleep 0.5; done
}
ask() { remote "timeout 90 opencode run -m local/fake/model $1"; }
said() { remote "grep -qF '$1' /tmp/req.jsonl" || { echo "not in the prompt: $1"; return 1; }; }
web_search() ( # the same container, started with a search server
  c=$(run -e WEB_SEARCH_URL=http://127.0.0.1:9000)
  trap 'docker rm -fv $c >/dev/null' EXIT
  prepare "$c"
  out=$(ask SEARCH 2>&1); echo "$out"
  [[ $out = *FOUND-IT* ]]
)
signed_commit() { # the private key stays with the client, in an ssh agent it forwards
  docker exec "$c" bash -c 'eval "$(ssh-agent -s)" >/dev/null; trap "ssh-agent -k >/dev/null" EXIT; ssh-add -q /tmp/key
    ssh -A '"$opts"' -i /tmp/key agent@127.0.0.1 "echo \$SSH_AUTH_SOCK; git init -q /tmp/repo && cd /tmp/repo && git commit -q --allow-empty -m signed && git verify-commit HEAD && git log -1 --format=%an/%ae/%G?"' > "$tmp/commit" 2>&1
  cat "$tmp/commit"; grep -qx /etc/agent/ssh-agent.sock "$tmp/commit" && grep -qx 'Test Operator/op@example.com/G' "$tmp/commit"
}
compose_env() { docker compose --env-file /dev/null -f "$here/../compose.yaml" config | grep -F WEB_SEARCH_URL; }
prepare "$c"

check "ssh with key, unprivileged"   'test "$(remote id -u)" != 0'
check "no capabilities"              'remote grep -q "^CapEff:.0000000000000000" /proc/self/status'
check "refuses to start without env" '! docker run --rm -e SSH_PUBLIC_KEY $image && ! docker run --rm -e INFERENCE_SERVER_URL $image && ! docker run --rm -e SSH_PUBLIC_KEY -e INFERENCE_SERVER_URL -e GIT_SIGNING_KEY=nonsense $image'
check "password auth refused"        'out=$(docker exec $c ssh $opts -o BatchMode=yes -o PubkeyAuthentication=no agent@127.0.0.1 true 2>&1 || true); grep -F "(publickey)" <<<"$out"'
check "root refused"                 '! docker exec $c ssh $opts -o BatchMode=yes -i /tmp/key root@127.0.0.1 true'
check "session starts in a writable home" 'remote "[[ \$PWD = /home/agent ]] && touch t && rm t"'
check "tools present"                'remote "for t in make ninja cmake meson gcc g++ clang clang++ clang-tidy clang-format ld.lld mold ccache bear rustc cargo cargo-clippy rustfmt rust-analyzer zig go gopls golangci-lint node npm npx pnpm bun bunx python3 uv ruff gdb lldb valgrind strace ltrace nm objdump readelf hexdump xxd hexyl git git-lfs gh delta difft rg fd sd ast-grep jq yq fzf bat tree tokei hyperfine ctags shellcheck shfmt cppcheck hadolint yamllint just entr sqlite3 tmux emacs vim curl wget docker chromium-browser opencode; do command -v \$t >/dev/null || { echo missing \$t; exit 1; }; done"'
check "compile C, C++, Rust, Go, Zig" 'remote "cd /tmp && echo \"int add(int a,int b){return a+b;} int main(){return add(1,-1);}\" > t.c && gcc -g t.c -o t && ./t && clang t.c -o tc && ./tc && zig cc t.c -o tz && ./tz && g++ -std=c++23 -x c++ t.c -o tpp && ./tpp && clang++ -x c++ t.c -o tcpp && ./tcpp && echo \"fn main(){}\" > r.rs && rustc r.rs && ./r && echo \"package main; func main(){}\" > g.go && go build -o g g.go && ./g && echo \"pub fn main() void {}\" > z.zig && zig build-exe z.zig && ./z"'
check "static C and C++"             'remote "cd /tmp && gcc -static t.c -o ts && g++ -static -x c++ t.c -o tsp && ./ts && ./tsp"'
check "gdb breakpoint"               'remote "gdb -q -batch -ex \"break add\" -ex run -ex bt /tmp/t" | grep -F "add (a=1, b=-1)"'
check "valgrind"                     'remote valgrind --error-exitcode=9 /tmp/t'
check "sanitizers catch an overflow" 'remote "cd /tmp && echo \"int main(int c,char**v){int a[2]={0}; return a[c+1];}\" > o.c && for cc in gcc clang; do \$cc -g -fsanitize=address,undefined o.c -o o && { ./o 2>&1 || true; } | grep -E \"stack-buffer-overflow|out of bounds\" || exit 1; done"'
check "node, pnpm, bun, python, uv"  'remote "node -e \"console.log(6*7)\" && bun -e \"console.log(6*7)\" && pnpm --version && uv venv -q /tmp/venv && /tmp/venv/bin/python -c \"print(6*7)\" && test \$(npm config get prefix) = /home/agent/.local"'
check "git identity from the environment" 'test "$(remote "git config user.name; git config user.email")" = "Test Operator
op@example.com"'
check "commit signed through the forwarded ssh agent" signed_commit
check "no agent, no commit"          '! remote "cd /tmp/repo && git commit --allow-empty -m unsigned"'
check "opencode talks to local only" 'ask ping | grep PONG && test "$(remote "opencode models")" = local/fake/model'
check "reads .env without asking"    'remote "echo FOUND-IT > /tmp/x.qa.env" && ask READENV | grep FOUND-IT'
check "no web search without a server" '! remote "grep -E \"\\\"name\\\": *\\\"websearch\\\"\" /tmp/req.jsonl"'
check "web search, custom server"    web_search
check "web search on unless turned off" 'compose_env | grep -F "http://searxng:8080" && WEB_SEARCH_URL= compose_env | grep -F "\"\""'
check "workspace rules, ponytail"    'said "Working in this workspace" && said "Check your work before you report it" && said "PONYTAIL MODE ACTIVE" && said ponytail-review'
# The first listing in a directory returns before the server is up, hence the retries.
check "Playwright MCP connects"      'for _ in {1..10}; do out=$(remote "opencode mcp list"); grep -q "playwright.* connected" <<<"$out" && break; sleep 1; done; echo "$out"; grep -q "playwright.* connected" <<<"$out"'
check "Playwright renders a page, saves a PDF" 'ask BROWSE | grep FOUND-IT && remote "ls /tmp/playwright/*.pdf"'
# gofmt is what every Go project uses; shfmt would restyle scripts that never asked for it.
check "formats Go on write, leaves shell alone" 'ask WRITEGO && remote "grep -qx \"func main() {}\" fmt/x.go" && ask WRITESH && remote "grep -q \"^        echo\" fmt/x.sh"'

# Part 2
mkdir -m 777 "$tmp/data"
cat > "$tmp/override.yaml" <<YAML
services:
  dev:
    image: $image
    volumes: ["$tmp/data:/home/agent"]
  docker:
    ports: !override []
    volumes: ["$tmp/data:/home/agent"]
YAML
in_docker() { # builds an image from a program compiled here, runs it with a published port and a bind mount
  remote 'set -e; mkdir -p ~/app/out && cd ~/app
    echo "package main; import (\"net/http\"; \"os\"); func main() { os.WriteFile(\"/out/f\", nil, 0o644); http.ListenAndServe(\":8000\", http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.Write([]byte(\"HELLO\")) })) }" > main.go
    CGO_ENABLED=0 go build -o srv main.go && printf "FROM scratch\nCOPY srv /srv\nENTRYPOINT [\"/srv\"]\n" > Dockerfile
    docker build -q -t app . && docker run -d --name app -p 8000:8000 -v ~/app/out:/out app
    curl -sS --retry 10 --retry-delay 1 --retry-all-errors localhost:8000 | grep HELLO
    test "$(stat -c %u out/f)" = "$(id -u)"; docker rm -f app'
}
check "compose stack starts"         'compose up -d --no-build && c=$(compose ps -q dev) && [[ $c ]] && prepare "$c"'
c=$(compose ps -q dev) || true
check "still no capabilities"        'remote grep -q "^CapEff:.0000000000000000" /proc/self/status'
check "docker: rootless daemon"      'for _ in {1..30}; do out=$(remote docker info 2>&1) && break; sleep 1; done; grep -F rootless <<<"$out" || { echo "$out"; false; }'
check "docker: build, run, port on localhost, bind mount" in_docker
check "docker compose"               'remote docker compose version'
check "host reachable by name"       'remote getent hosts host.docker.internal'
check "web search server answers"    'remote "curl -sS --retry 30 --retry-delay 1 --retry-all-errors \"\$WEB_SEARCH_URL/search?q=fedora&format=json\"" | grep "\"results\""'
exit $fail
