#!/usr/bin/env bash
# Checks of the recipe itself (run as root in the builder container):
#  1. a tag that no longer points at the pinned commit fails the build;
#  2. a patch that does not apply fails the build;
#  3. a patch that applies is built into the source package, and the build
#     carries the bumped <upstream>+kt<N> version.
# Uses sofia-sip, the smallest of the three sources.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# 1. Pin mismatch: pin sofia-sip to the commit of another tag.
cp "$ROOT/versions.env" "$T/versions.env"
other="$(git ls-remote --tags https://github.com/freeswitch/sofia-sip refs/tags/v1.13.19 | awk '{print $1}')"
[ -n "$other" ] || fail "could not look up sofia-sip v1.13.19"
sed -i "s/^SOFIA_SIP_COMMIT=.*/SOFIA_SIP_COMMIT=$other/" "$T/versions.env"
if VERSIONS_FILE="$T/versions.env" WORK="$T/work1" OUT="$T/out1" \
	"$ROOT/scripts/build-library.sh" sofia-sip > "$T/1.log" 2>&1; then
	fail "the build passed with a pin that does not match the tag"
fi
grep -q "pin mismatch" "$T/1.log" || { cat "$T/1.log"; fail "the build failed, but not on the pin"; }
pass "a pin that does not match the tag fails the build"

# 2. A patch that does not apply.
mkdir -p "$T/bad/sofia-sip"
cat > "$T/bad/sofia-sip/0001-does-not-apply.patch" <<'PATCH'
--- a/README
+++ b/README
@@ -1,1 +1,1 @@
-This line is not in the file.
+Neither is this one.
PATCH
if PATCHES_DIR="$T/bad" WORK="$T/work2" OUT="$T/out2" \
	"$ROOT/scripts/build-library.sh" sofia-sip > "$T/2.log" 2>&1; then
	fail "the build passed with a patch that does not apply"
fi
grep -q "does not apply" "$T/2.log" || { cat "$T/2.log"; fail "the build failed, but not on the patch"; }
pass "a patch that does not apply fails the build"

# 3. A patch that applies, with the build number bumped to 2.
. "$ROOT/versions.env"
git init -q "$T/src"
git -C "$T/src" fetch -q --depth 1 "$SOFIA_SIP_REPO" "$SOFIA_SIP_COMMIT"
git -C "$T/src" -c advice.detachedHead=false checkout -q FETCH_HEAD
echo "Built by the recipe test of freeswitch-packages." >> "$T/src/README"
mkdir -p "$T/good/sofia-sip"
git -C "$T/src" diff --no-prefix --src-prefix=a/ --dst-prefix=b/ > "$T/good/sofia-sip/0001-recipe-test.patch"
cp "$ROOT/versions.env" "$T/versions3.env"
sed -i "s/^SOFIA_SIP_KT=.*/SOFIA_SIP_KT=2/" "$T/versions3.env"
VERSIONS_FILE="$T/versions3.env" PATCHES_DIR="$T/good" WORK="$T/work3" OUT="$T/out3" \
	"$ROOT/scripts/build-library.sh" sofia-sip > "$T/3.log" 2>&1 || { tail -40 "$T/3.log"; fail "the build with a good patch failed"; }
want="${SOFIA_SIP_VERSION}+kt2-1"
[ -f "$T/out3/libsofia-sip-ua0_${want}_amd64.deb" ] || { ls "$T/out3"; fail "no libsofia-sip-ua0 $want"; }
tar -tJf "$T/out3/sofia-sip_${want}.debian.tar.xz" | grep -q "debian/patches/kt-0001-recipe-test.patch" ||
	fail "the patch is not in the source package"
(cd "$T" && dpkg-source -x "out3/sofia-sip_${want}.dsc" "$T/x" > /dev/null)
grep -q "Built by the recipe test" "$T/x/README" || fail "the patch is not applied in the source package"
pass "a good patch is in the source package and the build is version $want"
