#!/usr/bin/env bash
# NOTE: Usage: make-deb.sh VERSION REVISION BUILD_DIR DIST_DIR PACKAGE... where PACKAGE is client or server and BUILD_DIR is build-static.sh's /out.
set -euo pipefail
umask 022

version=$1
revision=$2
build_dir=$3
dist_dir=$4
shift 4

repo_root=$(cd "$(dirname "$0")/.." && pwd)
arch=$(dpkg --print-architecture)
deb_version=$version-$revision

# NOTE: Maintainer scripts carry a #@TAKEOVER_LIB@ line that becomes the package's takeover list plus deb/common/takeover.sh.
render_maintainer_script() {
    local template=$1 name=$2 takeover_list=$3 output=$4 lib
    lib=$(mktemp)
    {
        echo "PACKAGE=$name"
        echo "TAKEOVER_LIST='"
        cat "$takeover_list"
        echo "'"
        cat "$repo_root/deb/common/takeover.sh"
    } > "$lib"
    sed -e "/^#@TAKEOVER_LIB@\$/{r $lib" -e 'd}' "$template" > "$output"
    rm -f "$lib"
    grep -q '^PACKAGE=' "$output" || { echo "$template lacks #@TAKEOVER_LIB@" >&2; exit 1; }
    chmod 0755 "$output"
}

build_package() {
    local kind=$1
    local deb_dir=$repo_root/deb/$kind
    local name=openssh-$kind-static
    local stage file path target installed_size
    stage=$(mktemp -d)
    chmod 0755 "$stage"

    while read -r file; do
        [[ -n $file ]] || continue
        install -D -m "$(stat -c %a "$build_dir/tree/$file")" "$build_dir/tree/$file" "$stage/$file"
    done < "$deb_dir/files"
    install -D -m 0644 "$build_dir/LICENCE" "$stage/usr/share/doc/$name/copyright"

    while read -r path target; do
        [[ -n $path ]] || continue
        [[ -x $stage$target ]] || { echo "$name: takeover target $target for $path is not packaged" >&2; exit 1; }
    done < "$deb_dir/takeover.list"

    installed_size=$(du -sk "$stage" | cut -f1)
    install -d -m 0755 "$stage/DEBIAN"
    sed -e "s/@VERSION@/$deb_version/g" \
        -e "s/@ARCH@/$arch/g" \
        -e "s/@INSTALLED_SIZE@/$installed_size/g" \
        "$deb_dir/control.in" > "$stage/DEBIAN/control"
    for script in postinst prerm; do
        render_maintainer_script "$deb_dir/$script" "$name" "$deb_dir/takeover.list" "$stage/DEBIAN/$script"
    done

    mkdir -p "$dist_dir"
    dpkg-deb --root-owner-group -Zxz --build "$stage" "$dist_dir/${name}_${deb_version}_${arch}.deb"
    rm -rf "$stage"
}

for kind in "$@"; do
    case $kind in
        client|server) build_package "$kind" ;;
        *) echo "unknown package kind: $kind" >&2; exit 1 ;;
    esac
done
