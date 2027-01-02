#!/usr/bin/env bash
# Build the source and binary packages of sofia-sip or spandsp.
# Usage: scripts/build-library.sh sofia-sip|spandsp
set -euo pipefail
# shellcheck source=scripts/common.sh
. "$(dirname "$0")/common.sh"

name="${1:?usage: $0 sofia-sip|spandsp}"
case "$name" in
	sofia-sip) p=SOFIA_SIP ;;
	spandsp) p=SPANDSP ;;
	*) die "unknown library $name" ;;
esac

ver="$(kt_version "$p")"
src="$WORK/src/$name"
build="$WORK/build/$name"
fetch_source "$p" "$src"
epoch="$(git -C "$src" log -1 --format=%ct)"

rm -rf "$build"
mkdir -p "$build" "$OUT"
log "Creating ${name}_${ver}.orig.tar.xz from $(var "${p}_TAG")"
git -C "$src" archive --format=tar --prefix="$name-$ver/" HEAD -- . ':(exclude)debian' |
	xz -9 -T1 > "$build/${name}_${ver}.orig.tar.xz"
tar -C "$build" -xf "$build/${name}_${ver}.orig.tar.xz"
dir="$build/$name-$ver"
cp -a "$src/debian" "$dir/debian"
mkdir -p "$dir/debian/source"
echo "3.0 (quilt)" > "$dir/debian/source/format"

n="$(add_patches "$name" "$src" "$dir/debian")"
prepend_changelog "$dir/debian" "$name" "${ver}-1" "$epoch" \
	"Kulturtelefon build of $(var "${p}_TAG") ($(var "${p}_COMMIT")) with $n patch(es) from patches/$name."

apt-get update
install_build_deps "$dir"
(cd "$dir" && dpkg-source -b . && dpkg-buildpackage -b -us -uc)
mv -v "$build"/*.deb "$build"/*.dsc "$build"/*.orig.tar.* "$build"/*.debian.tar.* "$OUT"/
