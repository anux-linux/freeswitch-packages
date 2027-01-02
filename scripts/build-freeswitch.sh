#!/usr/bin/env bash
# Build the source and binary packages of FreeSWITCH with the modules in
# modules.conf, against the sofia-sip and spandsp packages in $OUT.
# Follows upstream's debian/util.sh (prep-create-orig, prep-create-dsc),
# without its download of the pocketsphinx, sphinxbase and siren tarballs,
# which no module we build needs.
set -euo pipefail
# shellcheck source=scripts/common.sh
. "$(dirname "$0")/common.sh"

ver="$(kt_version FREESWITCH)"
src="$WORK/src/freeswitch"
build="$WORK/build/freeswitch"
fetch_source FREESWITCH "$src"
epoch="$(git -C "$src" log -1 --format=%ct)"

log "Installing our sofia-sip and spandsp packages"
shopt -s nullglob
libs=("$OUT"/libsofia-sip-ua0_*.deb "$OUT"/libsofia-sip-ua-dev_*.deb "$OUT"/libspandsp4_*.deb "$OUT"/libspandsp4-dev_*.deb)
shopt -u nullglob
[ "${#libs[@]}" -eq 4 ] || die "expected the four sofia-sip and spandsp packages in $OUT, found ${#libs[@]}"
apt-get update
apt-get install -y --no-install-recommends "${libs[@]}"

log "Creating freeswitch_${ver}.orig.tar.xz from $(var FREESWITCH_TAG)"
# The version FreeSWITCH reports (freeswitch -version), as upstream's
# packages set it: <version>-release, plus our build number.
fsver="$(var FREESWITCH_VERSION)-release+kt$(var FREESWITCH_KT)"
(
	cd "$src"
	./build/set-fs-version.sh "$fsver" ""
	echo "$fsver" > .version
	# Leave out what upstream leaves out of its orig tarball.
	mv .gitattributes .gitattributes.orig
	grep -e '\bdebian-ignore\b' -e '\bdfsg-nonfree\b' .gitattributes.orig |
		sed -e 's/$/ export-ignore/' > .gitattributes
	git add -f configure.ac .version
	GIT_AUTHOR_DATE="@$epoch" GIT_COMMITTER_DATE="@$epoch" \
		git -c user.name="$DEBFULLNAME" -c user.email="$DEBEMAIL" \
		commit -q --allow-empty -m "Set version $fsver"
)
rm -rf "$build"
mkdir -p "$build" "$OUT"
git -C "$src" archive --worktree-attributes --format=tar --prefix="freeswitch-$ver/" HEAD |
	xz -9 -T1 > "$build/freeswitch_${ver}.orig.tar.xz"
tar -C "$build" -xf "$build/freeswitch_${ver}.orig.tar.xz"
dir="$build/freeswitch-$ver"
git -C "$src" archive --format=tar HEAD debian | tar -C "$dir" -xf -

log "Generating debian/control for the modules in modules.conf"
grep -v -e '^#' -e '^[[:space:]]*$' "$ROOT/modules.conf" > "$dir/debian/modules.conf"
(cd "$dir/debian" && ./bootstrap.sh -c "$(var CODENAME)")
# Drop the metapackages and the packages that need a module we do not
# build: they could never be installed from our repository.
python3 "$ROOT/scripts/prune-control.py" "$dir/debian/control" "$dir/debian/modules.conf"

n="$(add_patches freeswitch "$src" "$dir/debian")"
prepend_changelog "$dir/debian" freeswitch "${ver}-1" "$epoch" \
	"Kulturtelefon build of $(var FREESWITCH_TAG) ($(var FREESWITCH_COMMIT)) with $n patch(es) from patches/freeswitch."

install_build_deps "$dir"
# configure imports distutils for the Python ESL binding (--with-python3).
# Python 3.13 on Debian 13 has none; python3-setuptools provides it.
apt-get install -y --no-install-recommends python3-setuptools
(cd "$dir" && dpkg-source -b . && DEB_BUILD_OPTIONS="parallel=$(nproc) ${DEB_BUILD_OPTIONS:-}" dpkg-buildpackage -b -us -uc)
mv -v "$build"/*.deb "$build"/*.dsc "$build"/*.orig.tar.* "$build"/*.debian.tar.* "$OUT"/
