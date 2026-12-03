#!/bin/sh
# NOTE: Runs inside the pinned Alpine image with the repo at /work (verified source in /work/src) and an empty /out; needs VERSION.
set -eu

: "${VERSION:?}"
prefix=/usr/lib/openssh-static
src=/build/openssh-$VERSION
tree=/out/tree

fail() {
    echo "build-static: $*" >&2
    exit 1
}

# NOTE: Turns GSSAPI options in /etc/ssh/ssh_config from an error on every run into a debug message, since this build has no GSSAPI.
patch_gssapi_options() {
    entry='\{ "gssapi(authentication|delegatecredentials)", '
    [ "$(grep -cE "${entry}oUnsupported \}," readconf.c)" = 2 ] ||
        fail "readconf.c changed upstream; review the GSSAPI option patch"
    sed -i -E "s/(${entry})oUnsupported \},/\1oDeprecated },/" readconf.c
    [ "$(grep -cE "${entry}oDeprecated \}," readconf.c)" = 2 ] ||
        fail "GSSAPI option patch did not apply"
}

check_binaries() {
    for bin in "$tree$prefix"/bin/* "$tree$prefix"/sbin/* "$tree$prefix"/libexec/*; do
        if readelf -lW "$bin" | grep -q 'program interpreter' || readelf -dW "$bin" | grep -q '(NEEDED)'; then
            fail "$bin is not statically linked"
        fi
        if grep -qF "$src" "$bin"; then
            fail "$bin contains the build directory path"
        fi
    done
    "$tree$prefix/bin/ssh" -V 2>&1 | grep -q "^OpenSSH_${VERSION}, " || fail "ssh -V does not report $VERSION"
    "$tree$prefix/sbin/sshd" -V 2>&1 | grep -q "^OpenSSH_${VERSION}, " || fail "sshd -V does not report $VERSION"
}

sh /work/build/alpine-deps.sh install

mkdir -p /build
tar -xzf "/work/src/openssh-$VERSION.tar.gz" -C /build
cd "$src"
patch_gssapi_options

# NOTE: Paths match Ubuntu's debian/rules so ssh.service, sshd_config and login PATH behave as with the distribution sshd.
export CC=clang
LDFLAGS=-static PKG_CONFIG="pkg-config --static" ./configure \
    --prefix="$prefix" \
    --sysconfdir=/etc/ssh \
    --with-privsep-path=/run/sshd \
    --with-pid-dir=/run \
    --with-default-path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games \
    --with-superuser-path=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    --with-xauth=/usr/bin/xauth \
    --with-mantype=man \
    --disable-security-key \
    --disable-pkcs11 \
    --without-rpath

for define in WITH_OPENSSL SANDBOX_SECCOMP_FILTER; do
    grep -q "^#define $define 1" config.h || fail "configure did not enable $define"
done

make -j"$(nproc)"
make install-nokeys DESTDIR="$tree"
check_binaries

cp LICENCE /out/LICENCE
sh /work/build/alpine-deps.sh versions > /out/BUILDINFO
cat /out/BUILDINFO
