#!/usr/bin/env bash
# NOTE: Usage: run-e2e.sh BASE_IMAGE DEB_DIR VERSION WITH_SERVER. Boots BASE_IMAGE with systemd and runs e2e.sh inside it.
set -euo pipefail

base_image=$1
deb_dir=$2
version=$3
with_server=$4

repo_root=$(cd "$(dirname "$0")/.." && pwd)
image_tag=openssh-static-e2e:local

docker build --pull -t "$image_tag" --build-arg BASE_IMAGE="$base_image" "$repo_root/test"
container=$(docker run -d --privileged --cgroupns=private --tmpfs /run --tmpfs /run/lock "$image_tag")

cleanup() {
    local status=$?
    if [[ $status -ne 0 ]]; then
        echo "=== journal of the failed run"
        docker exec "$container" journalctl --no-pager -n 300 || true
    fi
    docker rm -f "$container" >/dev/null || true
    exit "$status"
}
trap cleanup EXIT

state=
for _ in $(seq 90); do
    state=$(docker exec "$container" systemctl is-system-running 2>/dev/null || true)
    [[ $state == running || $state == degraded ]] && break
    sleep 1
done
if [[ $state != running && $state != degraded ]]; then
    echo "systemd did not finish booting (state: ${state:-unknown})" >&2
    exit 1
fi

docker exec "$container" mkdir -p /e2e/debs
docker cp "$deb_dir/." "$container:/e2e/debs/"
docker cp "$repo_root/deb/client/takeover.list" "$container:/e2e/client.takeover"
docker cp "$repo_root/deb/server/takeover.list" "$container:/e2e/server.takeover"
docker cp "$repo_root/test/e2e.sh" "$container:/e2e/e2e.sh"
docker exec -e VERSION="$version" -e WITH_SERVER="$with_server" "$container" bash /e2e/e2e.sh
