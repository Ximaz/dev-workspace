"""Checks that DEPENDENCIES.md lists exactly what the repository pins. --latest looks up newer versions (needs gh and curl)."""
import json, pathlib, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

root = pathlib.Path(__file__).parent.parent
read = lambda path: (root / path).read_text()
COMMIT = re.compile(r"[0-9a-f]{12}")
# On Docker Hub, the tag that always names the newest image of the kind we pin.
FLOATING = {"library/docker": "dind-rootless"}

def pins():
    docker, found = read("Dockerfile"), set()
    everything = "\n".join(read(f) for f in ["Dockerfile", "compose.yaml", ".github/workflows/image.yml"])
    add = lambda kind, pairs: found.update((f"{kind}:{name}", version) for name, version in pairs)
    add("github", ((repo, sha[:12]) for repo, sha in re.findall(r"github\.com/([\w.-]+/[\w.-]+?)\.git[# ]([0-9a-f]{40})\b", docker)))
    add("github", ((repo, sha[:12]) for repo, sha in re.findall(r"uses: ([\w.-]+/[\w.-]+)\S*@([0-9a-f]{40})\b", everything)))
    add("github", re.findall(r"github\.com/([\w.-]+/[\w.-]+)/releases/download/([^/\s]+)/", docker))
    add("zig", (("ziglang.org", v) for v in re.findall(r"ziglang\.org/download/([^/\s]+)/", docker)))
    add("crates", re.findall(r" ([\w-]+)@(\d[\w.]*)", docker))
    add("hub", (("library/fedora", v) for v in re.findall(r"FROM fedora:(\S+)", everything)))
    add("hub", (("library/docker", v) for v in re.findall(r"image: docker:([^@\s]+)", everything)))
    add("hub", re.findall(r"(searxng/searxng):([^@\s]+)", everything))
    add("npm", json.loads(read("build/npm/package.json"))["dependencies"].items())
    # A commit nobody claimed: a new way to pin that the patterns above miss, or a copy that was not updated.
    known = {version for _, version in found}
    found.update(("unknown", sha[:12]) for sha in re.findall(r"\b[0-9a-f]{40}\b", everything) if sha[:12] not in known)
    return found

def table():
    for line in read("DEPENDENCIES.md").splitlines():
        if m := re.match(r"\| (.+?) \| (\S*) ?`(.+?)` \| `(.+?)` \| ?(.*?) ?\|$", line):
            yield m.groups()  # name, release of a commit, pin, upstream, constraint

def latest(row):
    _, release, pin, upstream, _ = row
    kind, name = upstream.split(":", 1)
    get = lambda *command: json.loads(subprocess.run(command, capture_output=True, text=True, check=True, timeout=60).stdout)
    web = lambda url: get("curl", "-fsSL", "-A", "deps-check", url)
    try:
        if kind == "github" and COMMIT.fullmatch(pin) and not release:
            new = get("gh", "api", f"repos/{name}/commits/HEAD")["sha"][:12]
        elif kind == "github":
            new = get("gh", "api", f"repos/{name}/releases/latest")["tag_name"]
        elif kind == "npm":
            new = web(f"https://registry.npmjs.org/{name}/latest")["version"]
        elif kind == "crates":
            new = web(f"https://crates.io/api/v1/crates/{name}")["crate"]["max_stable_version"]
        elif kind == "zig":
            new = max((v for v in web("https://ziglang.org/download/index.json") if v != "master"), key=lambda v: [int(n) for n in v.split(".")])
        else:  # a versioned tag that has the same digest as the floating one: ours if it still does
            floating = FLOATING.get(name, "latest")
            tags = web(f"https://hub.docker.com/v2/repositories/{name}/tags?page_size=100&name={FLOATING.get(name, '')}")["results"]
            digest = next(t["digest"] for t in tags if t["name"] == floating)
            same = [t["name"] for t in tags if t.get("digest") == digest and t["name"][0].isdigit()]
            new = pin if pin in same else max(same, key=len)
    except Exception as e:
        return None, f"lookup failed: {e!r}"
    return new == (release or pin), new

rows = list(table())
listed, real = {(upstream, pin) for _, _, pin, upstream, _ in rows}, pins()
for upstream, pin in sorted(real - listed):
    print(f"not in DEPENDENCIES.md: {upstream} {pin}")
for upstream, pin in sorted(listed - real):
    print(f"in DEPENDENCIES.md but not pinned: {upstream} {pin}")
failed = listed != real

if "--latest" in sys.argv:
    with ThreadPoolExecutor(8) as pool:
        for row, (current, new) in zip(rows, pool.map(latest, rows)):
            failed |= current is None
            if not current:
                print(f"{row[0]}: {row[1] or row[2]} -> {new}" + (f"\n    {row[4]}" if row[4] else ""))
elif not failed:
    print(f"ok    {len(rows)} dependencies match their pins")
sys.exit(failed)
