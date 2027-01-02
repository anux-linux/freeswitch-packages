#!/usr/bin/env bash
# Shared helpers for the build scripts. Source it, do not run it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSIONS_FILE="${VERSIONS_FILE:-$ROOT/versions.env}"
PATCHES_DIR="${PATCHES_DIR:-$ROOT/patches}"
WORK="${WORK:-$ROOT/work}"
OUT="${OUT:-$ROOT/out}"

# shellcheck source=versions.env
. "$VERSIONS_FILE"

export DEBIAN_FRONTEND=noninteractive
export DEBFULLNAME="anux-linux/freeswitch-packages"
export DEBEMAIL="anux-linux@users.noreply.github.com"

log() { echo "==> $*" >&2; }
die() { echo "ERROR: $*" >&2; exit 1; }

# var NAME: the value of NAME from versions.env, or fail.
var() {
	local n="$1"
	[ -n "${!n:-}" ] || die "$n is not set in $VERSIONS_FILE"
	printf '%s' "${!n}"
}

# kt_version PREFIX: <upstream>+kt<N>, the upstream part of our package version.
kt_version() {
	local up kt
	up="$(var "${1}_VERSION")"
	kt="$(var "${1}_KT")"
	[[ "$kt" =~ ^[1-9][0-9]*$ ]] || die "${1}_KT must be a positive integer"
	printf '%s+kt%s' "$up" "$kt"
}

# fetch_source PREFIX DEST: check out the pinned commit into DEST and fail
# unless the upstream tag still points at it.
fetch_source() {
	local p="$1" dest="$2" repo tag commit remote
	repo="$(var "${p}_REPO")"
	tag="$(var "${p}_TAG")"
	commit="$(var "${p}_COMMIT")"
	[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "${p}_COMMIT must be a full 40-character commit id"

	log "Checking that $repo tag $tag is $commit"
	# An annotated tag is listed twice; the ^{} line names the commit.
	remote="$(git ls-remote --tags "$repo" "refs/tags/$tag" "refs/tags/$tag^{}" |
		awk -v t="refs/tags/$tag" '$2 == t"^{}" {peeled=$1} $2 == t {plain=$1}
			END {print (peeled != "" ? peeled : plain)}')"
	[ -n "$remote" ] || die "$repo has no tag $tag"
	[ "$remote" = "$commit" ] || die "pin mismatch: $repo tag $tag is $remote, versions.env pins $commit"

	rm -rf "$dest"
	git init -q "$dest"
	git -C "$dest" fetch -q --depth 1 "$repo" "$commit"
	git -C "$dest" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
	[ "$(git -C "$dest" rev-parse HEAD)" = "$commit" ] || die "checked out the wrong commit for $p"
}

# add_patches NAME SRC DEBDIR: check that every patch in patches/NAME applies
# to SRC (in order), then add them to DEBDIR/patches/series, where
# dpkg-source and dpkg-buildpackage apply them. A patch that does not apply
# fails the build. Prints the number of patches.
add_patches() {
	local name="$1" src="$2" debdir="$3" n=0 f base check
	check="$(mktemp -d)"
	git -C "$src" worktree add -q --detach "$check" HEAD
	mkdir -p "$debdir/patches"
	touch "$debdir/patches/series"
	for f in "$PATCHES_DIR/$name"/*.patch; do
		[ -e "$f" ] || continue
		base="$(basename "$f")"
		git -C "$check" apply --whitespace=nowarn "$f" || die "patch $name/$base does not apply"
		cp "$f" "$debdir/patches/kt-$base"
		echo "kt-$base" >> "$debdir/patches/series"
		n=$((n + 1))
	done
	git -C "$src" worktree remove --force "$check"
	[ -s "$debdir/patches/series" ] || rm -f "$debdir/patches/series"
	rmdir "$debdir/patches" 2>/dev/null || true
	echo "$n"
}

# prepend_changelog DEBDIR SOURCE VERSION EPOCH TEXT: add our entry on top of
# debian/changelog, dated to the pinned commit so the build is reproducible.
prepend_changelog() {
	local debdir="$1" source="$2" version="$3" epoch="$4" text="$5" tmp
	tmp="$(mktemp)"
	{
		echo "$source ($version) $(var CODENAME); urgency=medium"
		echo
		echo "  * $text"
		echo
		echo " -- $DEBFULLNAME <$DEBEMAIL>  $(LC_ALL=C date -u -R -d "@$epoch")"
		echo
		cat "$debdir/changelog"
	} > "$tmp"
	mv "$tmp" "$debdir/changelog"
}

# install_build_deps DIR: install the build dependencies of DIR/debian/control.
install_build_deps() {
	(cd "$1" && mk-build-deps --install --remove \
		--tool "apt-get -o Debug::pkgProblemResolver=yes -y --no-install-recommends" debian/control)
	rm -f "$1"/*-build-deps_*.buildinfo "$1"/*-build-deps_*.changes
}
