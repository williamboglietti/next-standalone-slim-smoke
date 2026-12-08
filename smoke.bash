#!/usr/bin/env bash
set -euo pipefail

printf 'TESTED_SOURCE %s\n' "$(git rev-parse HEAD)"
sha256sum fixture/Dockerfile fixture/package-lock.json
[[ "$(uname -s)/$(uname -m)" == Linux/x86_64 ]]
read -r engine platform < <(docker version --format '{{.Server.Version}} {{.Server.Os}}/{{.Server.Arch}}')
[[ "$platform" == linux/amd64 && "$engine" =~ ^([0-9]+)\. ]]
(( BASH_REMATCH[1] >= 28 ))
printf 'ENGINE %s %s\n' "$engine" "$platform"
tag="standalone-smoke:${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:?}"
container=''
cleanup() {
    local rc=$? cleanup_error=0
    trap - EXIT
    if [[ -n "$container" ]]; then
        if (( rc != 0 )); then docker logs --tail 40 "$container" >&2 || true; fi
        docker rm -f -v "$container" >/dev/null || cleanup_error=1
    fi
    if docker image inspect "$tag" >/dev/null 2>&1; then
        docker image rm "$tag" >/dev/null || cleanup_error=1
    fi
    if (( cleanup_error != 0 )); then exit 1; fi
    printf 'CLEANUP completed\n'
    exit "$rc"
}
trap cleanup EXIT
docker build --platform linux/amd64 --pull --progress plain --tag "$tag" fixture
docker image inspect --format 'IMAGE {{.Id}} {{.Os}}/{{.Architecture}} {{.Config.User}} {{json .Config.Cmd}}' "$tag"
[[ "$(docker image inspect --format '{{.Os}}/{{.Architecture}} {{.Config.User}} {{json .Config.Cmd}}' "$tag")" == 'linux/amd64 smoke ["node","server.js"]' ]]
container="$(docker create --pull=never --publish 127.0.0.1::3000/tcp "$tag")"
docker start "$container" >/dev/null
mapping="$(docker port "$container" 3000/tcp)"
[[ "$mapping" =~ ^127\.0\.0\.1:([1-9][0-9]{0,4})$ ]]
port="${BASH_REMATCH[1]}"
printf 'BIND %s\n' "$mapping"
for (( attempt=0; attempt<40; attempt++ )); do
    state="$(docker inspect --format '{{.State.Status}}/{{.State.Health.Status}}' "$container")"
    case "$state" in
      running/healthy) break ;;
      running/starting) sleep 2 ;;
      *) printf 'Container state: %s\n' "$state" >&2; exit 1 ;;
    esac
done
[[ "$state" == running/healthy ]]
printf 'HEALTH %s\n' "$state"
docker exec "$container" node -e '
const assert = require("node:assert/strict");
const fs = require("node:fs");
const status = fs.readFileSync("/proc/1/status", "utf8");
assert.match(status, /^Uid:\s+1001\s+1001\s+1001\s+1001$/m);
assert.match(status, /^Gid:\s+65534\s+65534\s+65534\s+65534$/m);
assert.equal(process.getuid(), 1001);
assert.equal(process.getgid(), 65534);
assert.match(process.version, /^v24\./);
assert.match(fs.readFileSync("/etc/os-release", "utf8"), /^VERSION_CODENAME=trixie$/m);
console.log("RUNTIME Debian trixie", process.version, "Next", require("next/package.json").version, "UID", process.getuid(), "GID", process.getgid());
'
python3 - "$port" "$container" <<'PY'
from hashlib import sha256
from html.parser import HTMLParser
from http.client import HTTPConnection
import json
import re
import subprocess
import sys

port, container = sys.argv[1:]


class Styles(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = set()

    def handle_starttag(self, tag, attrs):
        fields = dict(attrs)
        if tag == "link" and fields.get("rel") == "stylesheet":
            url = fields.get("href", "")
            if not re.fullmatch(r"/_next/static/(?:[\w-]+/)*[\w.-]+\.css", url, re.ASCII):
                raise RuntimeError(f"Unexpected stylesheet {url}")
            self.urls.add(url)


def fetch(path, mime):
    with_closing = HTTPConnection("127.0.0.1", int(port), timeout=5)
    try:
        with_closing.request("GET", path)
        response = with_closing.getresponse()
        media = response.headers.get_content_type()
        if response.status != 200 or media != mime:
            raise RuntimeError(f"{path}: HTTP {response.status}, {media}")
        return response.read()
    finally:
        with_closing.close()


if json.loads(fetch("/api/health", "application/json")) != {"status": "ok", "fixture": True}:
    raise RuntimeError("Unexpected health payload")
print("HTTP /api/health 200 fixture=true")
page = fetch("/", "text/html")
if b"Sample storefront" not in page or b"Demo notebook" not in page:
    raise RuntimeError("Fixture content missing")
print("HTTP / 200 SHA256", sha256(page).hexdigest())
parser = Styles()
parser.feed(page.decode("utf-8"))
if not parser.urls:
    raise RuntimeError("No CSS linked")
rule_present = False
for url in sorted(parser.urls):
    data = fetch(url, "text/css")
    path = "/srv/fixture/.next/static/" + url.removeprefix("/_next/static/")
    on_disk = subprocess.check_output(["docker", "exec", container, "cat", path], timeout=10)
    if not data or data != on_disk:
        raise RuntimeError(f"CSS bytes differ for {url}")
    rule_present |= b".fixture-card" in data
    print(f"CSS {url} HTTP 200 {len(data)} bytes SHA256 {sha256(data).hexdigest()}")
if not rule_present:
    raise RuntimeError("Fixture CSS rule missing")
PY
printf 'RESULT standalone-health-page-css verified\n'
