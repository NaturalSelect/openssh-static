# shellcheck shell=sh
# NOTE: Spliced into maintainer scripts by make-deb.sh after PACKAGE and TAKEOVER_LIST ("path target" per line) are defined.

takeover_all() {
    while read -r path target; do
        [ -n "$path" ] || continue
        if [ "$(dpkg-divert --listpackage "$path")" != "$PACKAGE" ]; then
            dpkg-divert --package "$PACKAGE" --add --rename --divert "$path.distrib" "$path"
        fi
        ln -sfn "$target" "$path.openssh-static-new"
        mv -fT "$path.openssh-static-new" "$path"
    done <<EOF
$TAKEOVER_LIST
EOF
}

# NOTE: Sets takeover_released=1 when at least one path went back to the system package.
release_all() {
    takeover_released=0
    while read -r path target; do
        [ -n "$path" ] || continue
        [ "$(dpkg-divert --listpackage "$path")" = "$PACKAGE" ] || continue
        if [ -L "$path" ] && [ "$(readlink "$path")" = "$target" ]; then
            rm -f "$path"
        fi
        dpkg-divert --package "$PACKAGE" --remove --rename --divert "$path.distrib" "$path"
        takeover_released=1
    done <<EOF
$TAKEOVER_LIST
EOF
}
