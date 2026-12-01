#!/usr/bin/env bash
set -euo pipefail

sha=${1:?release commit required}
archive=${2:?image archive required}
checksum=${3:?image checksum required}
[[ $sha =~ ^[0-9a-f]{40}$ && $checksum =~ ^[0-9a-f]{64}$ ]]

root=/opt/reading-platform
env_file=$root/shared/deploy.env
cd "$root/current"
exec 9>"$root/shared/app-release.lock"
flock -w 180 9

image="reading-platform:$sha"
compose=(docker compose --env-file "$env_file")
previous=$("${compose[@]}" config --images app)
[[ -n $previous && $previous != *$'\n'* ]]
docker image inspect "$previous" >/dev/null
printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -
docker load -i "$archive"
[[ $(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image") == "$sha" ]]
check_application() {
  "${compose[@]}" exec -T app python -c '
import json, re, urllib.request
base = "http://127.0.0.1:8000"
def read(path):
    with urllib.request.urlopen(base + path, timeout=10) as response:
        return response.read()
assert json.loads(read("/api/health"))["status"] == "ok"
assert any(item["word"] == "additional" for item in json.loads(read("/api/vocabulary/words?q=additional"))["items"])
html = read("/")
assert b"id=\"app\"" in html
assert read(re.search(rb"src=\"(/assets/[^\"]+\.js)\"", html)[1].decode())
' </dev/null
  echo "Internal app verified: health, vocabulary, homepage and JavaScript."
  local origin=(curl -fsS --max-time 15 --noproxy '*' --resolve ty.1byte.online:443:127.0.0.1)
  "${origin[@]}" https://ty.1byte.online/api/health | grep -F '"status":"ok"'
  "${origin[@]}" 'https://ty.1byte.online/api/vocabulary/words?q=additional' | grep -F '"word":"additional"' >/dev/null
  "${origin[@]}" https://ty.1byte.online/ | grep -F 'id="app"'
  echo "Local NGINX verified: health, vocabulary and homepage."
}
if [[ $previous == "$image" ]]; then
  "${compose[@]}" up -d --no-build --no-deps --wait --wait-timeout 120 app
  check_application
  exit
fi

bash deploy/backup.sh </dev/null
next_env=$(mktemp "$root/shared/deploy.env.XXXXXXXX")
rollback=0
finish() {
  local status=$?
  trap - EXIT
  if (( rollback )); then
    echo "Deployment failed; restoring $previous" >&2
    APP_IMAGE="$previous" "${compose[@]}" up -d --no-build --no-deps --wait --wait-timeout 120 app || status=1
  fi
  rm -f "$next_env"
  exit "$status"
}
trap finish EXIT
awk '!/^[[:space:]]*(export[[:space:]]+)?APP_IMAGE[[:space:]]*=/' "$env_file" > "$next_env"
printf '\nAPP_IMAGE=%s\n' "$image" >> "$next_env"
rollback=1
APP_IMAGE="$image" "${compose[@]}" up -d --no-build --no-deps --wait --wait-timeout 120 app
check_application
mv -f "$next_env" "$env_file"
rollback=0
