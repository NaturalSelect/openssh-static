#!/usr/bin/env bash
# NOTE: Reads EVENT_NAME, INPUT_VERSION, INPUT_REVISION, ALPINE_IMAGE, GITHUB_REPOSITORY, GH_TOKEN; writes build decisions to GITHUB_OUTPUT.
set -euo pipefail

server_min_version=10.6p2
listing_url=https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/
repo_root=$(cd "$(dirname "$0")/.." && pwd)

latest_upstream_version() {
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 "$listing_url" |
        grep -oE 'openssh-[0-9]+\.[0-9]+p[0-9]+\.tar\.gz' |
        sed -E 's/^openssh-(.*)\.tar\.gz$/\1/' |
        sort -uV | tail -n1
}

# NOTE: Usage: version_at_least VERSION MINIMUM
version_at_least() {
    [[ $(printf '%s\n' "$1" "$2" | sort -V | head -n1) == "$2" ]]
}

released_revisions() {
    local escaped=${1//./\\.}
    gh release list -R "$GITHUB_REPOSITORY" --limit 1000 --json tagName --jq '.[].tagName' |
        sed -nE "s/^v${escaped}-([0-9]+)\$/\1/p" | sort -n
}

current_alpine_deps() {
    docker run --rm -v "$repo_root:/work:ro" "$ALPINE_IMAGE" \
        sh -c 'sh /work/build/alpine-deps.sh install >/dev/null && sh /work/build/alpine-deps.sh versions'
}

released_alpine_deps() {
    gh release download "$1" -R "$GITHUB_REPOSITORY" -p BUILDINFO-amd64 -O - 2>/dev/null || true
}

if [[ $EVENT_NAME == workflow_dispatch ]]; then
    version=${INPUT_VERSION:-$(latest_upstream_version)}
    revision=${INPUT_REVISION:-1}
else
    version=$(latest_upstream_version)
    revision=
fi

if [[ ! $version =~ ^[0-9]+\.[0-9]+p[0-9]+$ ]]; then
    echo "invalid OpenSSH version: '$version'" >&2
    exit 1
fi
existing=$(released_revisions "$version")

build=false
if [[ $EVENT_NAME == workflow_dispatch ]]; then
    if [[ ! $revision =~ ^[1-9][0-9]*$ ]]; then
        echo "invalid revision: '$revision'" >&2
        exit 1
    fi
    if grep -qx "$revision" <<<"$existing"; then
        echo "v$version-$revision is already released; pick a higher revision" >&2
        exit 1
    fi
    build=true
    reason="手动触发"
elif [[ -z $existing ]]; then
    revision=1
    build=true
    reason="上游发布新版本"
else
    last=$(tail -n1 <<<"$existing")
    current=$(current_alpine_deps)
    released=$(released_alpine_deps "v$version-$last")
    if [[ $current != "$released" ]]; then
        revision=$((last + 1))
        build=true
        reason="Alpine 中静态链接的库有更新"
    else
        revision=$last
        reason="无变化"
    fi
fi

with_server=false
if version_at_least "$version" "$server_min_version"; then
    with_server=true
fi

{
    echo "version=$version"
    echo "revision=$revision"
    echo "tag=v$version-$revision"
    echo "build=$build"
    echo "with_server=$with_server"
    echo "reason=$reason"
} | tee -a "$GITHUB_OUTPUT"
