#!/bin/sh
# NOTE: Usage: alpine-deps.sh install|versions. Runs inside the pinned Alpine image.
set -eu

# NOTE: These end up inside the static binaries, so a version change in any of them requires a rebuild.
linked_packages="openssl-libs-static zlib-static musl-dev"
tool_packages="build-base clang linux-headers openssl-dev zlib-dev"

print_versions() {
    db=/lib/apk/db/installed
    [ -f "$db" ] || db=/usr/lib/apk/db/installed
    for pkg in $linked_packages; do
        awk -v want="$pkg" '
            /^P:/ { name = substr($0, 3) }
            /^V:/ && name == want { print want "=" substr($0, 3); found = 1 }
            END { exit !found }
        ' "$db" || { echo "package not installed: $pkg" >&2; exit 1; }
    done
}

case "${1:-}" in
    install)
        # shellcheck disable=SC2086
        apk add --no-cache $linked_packages $tool_packages
        ;;
    versions)
        print_versions
        ;;
    *)
        echo "usage: $0 install|versions" >&2
        exit 1
        ;;
esac
