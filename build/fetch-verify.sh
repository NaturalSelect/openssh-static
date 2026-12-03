#!/usr/bin/env bash
# NOTE: Usage: fetch-verify.sh VERSION OUTDIR. Accepts the tarball only if the key pinned in UPSTREAM_KEY_FPR signed it.
set -euo pipefail

version=$1
outdir=$2

if [[ ! $version =~ ^[0-9]+\.[0-9]+p[0-9]+$ ]]; then
    echo "invalid OpenSSH version: $version" >&2
    exit 1
fi

repo_root=$(cd "$(dirname "$0")/.." && pwd)
pinned_fpr=$(tr -d ' \n' < "$repo_root/UPSTREAM_KEY_FPR")
base_url=https://cdn.openbsd.org/pub/OpenBSD/OpenSSH
tarball=openssh-$version.tar.gz

mkdir -p "$outdir"
cd "$outdir"

fetch() {
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 -o "$2" "$1"
}
fetch "$base_url/portable/$tarball" "$tarball"
fetch "$base_url/portable/$tarball.asc" "$tarball.asc"
fetch "$base_url/RELEASE_KEY.asc" RELEASE_KEY.asc

GNUPGHOME=$(mktemp -d)
export GNUPGHOME
trap 'rm -rf "$GNUPGHOME"' EXIT
gpg --batch --quiet --import RELEASE_KEY.asc 2>/dev/null

if ! status=$(gpg --batch --status-fd 1 --verify "$tarball.asc" "$tarball" 2>/dev/null); then
    echo "signature verification failed for $tarball" >&2
    exit 1
fi

# NOTE: RELEASE_KEY.asc holds several keys, so a good signature alone is not enough; field 12 of VALIDSIG is the primary key fingerprint.
good_count=$(awk '$2 == "GOODSIG"' <<<"$status" | wc -l)
signer_fpr=$(awk '$2 == "VALIDSIG" { print $12 }' <<<"$status")
if [[ $good_count -ne 1 || $signer_fpr != "$pinned_fpr" ]]; then
    echo "$tarball is not signed by the pinned key $pinned_fpr (signer: ${signer_fpr:-none})" >&2
    exit 1
fi

sha256sum "$tarball" | cut -d' ' -f1 > "$tarball.sha256"
echo "verified $tarball, signer $signer_fpr, sha256 $(cat "$tarball.sha256")"
