#!/usr/bin/env bash
# Upload the binary packages in a directory to the Artifact Registry apt
# repository. Usage: scripts/publish.sh [--dry-run] <package dir>
#
# - A package whose name, version and architecture are already in the
#   repository is skipped: the version follows from the pins and the build
#   number, so the same version means the same recipe (owner decision
#   2027-01-02). Bump <NAME>_KT in versions.env to publish a changed build.
# - The freeswitch package of this build must not be there yet: a release
#   tag publishes once. It is uploaded last, so a run that failed halfway can
#   be run again.
# - Any upload error fails the run; nothing is ever overwritten.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=versions.env
. "$ROOT/versions.env"

PROJECT="${AR_PROJECT:-kulturtelefon}"
LOCATION="${AR_LOCATION:-europe-west3}"
REPOSITORY="${AR_REPOSITORY:-freeswitch}"
BASE="${AR_BASE_URL:-https://${LOCATION}-apt.pkg.dev/projects/${PROJECT}}"

dry_run=false
if [ "${1:-}" = "--dry-run" ]; then dry_run=true; shift; fi
dir="${1:?usage: $0 [--dry-run] <package dir>}"

log() { echo "==> $*" >&2; }
die() { echo "ERROR: $*" >&2; exit 1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# published_index: "name version arch" for every package in the repository,
# read from its public Packages indexes (no login needed).
published_index() {
	local arch code
	: > "$tmp/published"
	for arch in amd64 all; do
		code="$(curl -sS -o "$tmp/Packages" -w '%{http_code}' \
			"$BASE/dists/$REPOSITORY/main/binary-$arch/Packages")" || die "cannot reach $BASE"
		case "$code" in
			200) awk '/^Package:/ {p=$2} /^Version:/ {v=$2} /^Architecture:/ {a=$2}
				/^$/ {if (p != "") print p, v, a; p=""} END {if (p != "") print p, v, a}' \
				"$tmp/Packages" >> "$tmp/published" ;;
			404) ;; # empty repository or no package of this architecture yet
			*) die "$BASE/dists/$REPOSITORY/main/binary-$arch/Packages answered HTTP $code" ;;
		esac
	done
}

fs_version="${FREESWITCH_VERSION}+kt${FREESWITCH_KT}-1"
shopt -s nullglob
debs=("$dir"/*.deb)
shopt -u nullglob
[ "${#debs[@]}" -gt 0 ] || die "no packages in $dir"

published_index
log "$(wc -l < "$tmp/published") package versions already in $REPOSITORY"
if grep -Fxq "freeswitch $fs_version amd64" "$tmp/published"; then
	die "freeswitch $fs_version is already published: a release tag publishes once"
fi

upload=() last=""
for deb in "${debs[@]}"; do
	name="$(dpkg-deb -f "$deb" Package)"
	version="$(dpkg-deb -f "$deb" Version)"
	arch="$(dpkg-deb -f "$deb" Architecture)"
	case "$name" in *-dbg|*-dbgsym) die "debug package $name does not belong in $dir" ;; esac
	if grep -Fxq "$name $version $arch" "$tmp/published"; then
		log "skip $name $version ($arch): already published"
		continue
	fi
	if [ "$name" = freeswitch ]; then
		[ "$version" = "$fs_version" ] || die "freeswitch is $version, versions.env says $fs_version"
		last="$deb"
	else
		upload+=("$deb")
	fi
done
[ -n "$last" ] || die "no freeswitch package in $dir"
upload+=("$last")

for deb in "${upload[@]}"; do
	if $dry_run; then
		log "would upload $(basename "$deb")"
	else
		log "upload $(basename "$deb")"
		gcloud artifacts apt upload "$REPOSITORY" --project="$PROJECT" --location="$LOCATION" \
			--source="$deb" --quiet
	fi
done
$dry_run && exit 0

# The index is rebuilt after an upload; wait until freeswitch shows up.
for _ in $(seq 1 30); do
	published_index
	if grep -Fxq "freeswitch $fs_version amd64" "$tmp/published"; then
		log "freeswitch $fs_version is in the repository index"
		exit 0
	fi
	sleep 10
done
die "freeswitch $fs_version did not appear in the repository index within 5 minutes"
