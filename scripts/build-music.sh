#!/usr/bin/env bash
# Build freeswitch-music-default from the upstream release tarballs of
# freeswitch/freeswitch-sounds (one per sample rate), each checked against
# its SHA-256 in sounds.sha256.
set -euo pipefail
# shellcheck source=scripts/common.sh
. "$(dirname "$0")/common.sh"

ver="$(kt_version MUSIC)-1"
base="$(var MUSIC_BASE_URL)"
up="$(var MUSIC_VERSION)"
dl="$WORK/download/music"
pkg="$WORK/build/music/freeswitch-music-default"
rm -rf "$pkg"
mkdir -p "$dl" "$pkg/DEBIAN" "$pkg/usr/share/freeswitch/sounds" "$pkg/usr/share/doc/freeswitch-music-default" "$OUT"

for rate in $(var MUSIC_RATES); do
	f="freeswitch-sounds-music-$rate-$up.tar.gz"
	want="$(awk -v f="$f" '$2 == f {print $1}' "$ROOT/sounds.sha256")"
	[ -n "$want" ] || die "$f has no checksum in sounds.sha256"
	[ -f "$dl/$f" ] || curl -sSfL --retry 3 -o "$dl/$f" "$base/$f"
	echo "$want  $dl/$f" | sha256sum -c --quiet - || die "checksum mismatch for $f"
	tar -xzf "$dl/$f" -C "$pkg/usr/share/freeswitch/sounds" --no-same-owner --no-same-permissions
done

cat > "$pkg/usr/share/doc/freeswitch-music-default/copyright" <<COPYRIGHT
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: freeswitch-sounds (music)
Source: $base

Files: *
Copyright: Recordings distributed by Musopen (https://musopen.org) as public domain
License: public-domain
 The recordings come from Musopen, a library of copyright-free (public
 domain) music, as stated in music/LICENSE of freeswitch/freeswitch-sounds.
COPYRIGHT

size="$(du -sk "$pkg/usr" | cut -f1)"
cat > "$pkg/DEBIAN/control" <<CONTROL
Package: freeswitch-music-default
Version: $ver
Architecture: all
Maintainer: $DEBFULLNAME <$DEBEMAIL>
Installed-Size: $size
Provides: freeswitch-music
Section: comm
Priority: optional
Homepage: https://github.com/freeswitch/freeswitch-sounds
Description: Music on hold for FreeSWITCH (8, 16, 32 and 48 kHz)
 The default music on hold of FreeSWITCH, release $up of freeswitch-sounds,
 at the sample rates $(var MUSIC_RATES) Hz, installed in
 /usr/share/freeswitch/sounds/music/<rate>.
CONTROL

# Reproducible: fixed timestamps and owners. The date is the last commit that
# changed the music pins (0 outside a git checkout).
epoch="$(git -C "$ROOT" log -1 --format=%ct -- versions.env sounds.sha256 2>/dev/null || true)"
epoch="${epoch:-0}"
find "$pkg" -exec touch -h -d "@$epoch" {} +
find "$pkg" -type d -exec chmod 0755 {} +
find "$pkg" -type f -exec chmod 0644 {} +
SOURCE_DATE_EPOCH="$epoch" dpkg-deb --root-owner-group -Zxz --build "$pkg" "$OUT/freeswitch-music-default_${ver}_all.deb"
