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
if [[ $previous == "$image" ]]; then
  "${compose[@]}" up -d --no-build --no-deps --wait --wait-timeout 120 app
  exit
fi

bash deploy/backup.sh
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
"${compose[@]}" exec -T app python -c '
import json, urllib.request
with urllib.request.urlopen("http://127.0.0.1:8000/api/vocabulary/words?q=additional", timeout=10) as response:
    assert any(item["word"] == "additional" for item in json.load(response)["items"])
'
mv -f "$next_env" "$env_file"
rollback=0
