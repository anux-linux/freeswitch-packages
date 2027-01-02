#!/usr/bin/env bash
# Offline tests of scripts/upstream-check.py, with fixtures in tests/upstream/
# (invented tags and advisories). No network, no GitHub token.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FX="$ROOT/tests/upstream"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { python3 "$ROOT/scripts/upstream-check.py" --dry-run --tags-fixture "$FX/tags.json" "$@"; }
echo '{}' > "$T/none.json"
echo '[]' > "$T/open.json"
opened() { grep -c '^WOULD OPEN: ' "$1" || true; }

# 1. Current pins, no advisory: nothing to report. Tags such as v.1.3.12 or
#    v1.11.6-rc1 are not releases and must not count as newer.
run --advisories-fixture "$T/none.json" --open-titles-fixture "$T/open.json" > "$T/1.log"
[ "$(opened "$T/1.log")" = 0 ] || { cat "$T/1.log"; fail "current pins reported something"; }
grep -q '0 finding(s), 0 new issue(s)' "$T/1.log" || fail "current pins: summary line"
pass "current pins and no advisory open nothing"

# 2. FreeSWITCH pinned one version back: exactly one Upstream issue.
run --advisories-fixture "$T/none.json" --open-titles-fixture "$T/open.json" \
	--pretend-pin freeswitch=1.11.4 > "$T/2.log"
[ "$(opened "$T/2.log")" = 1 ] || { cat "$T/2.log"; fail "expected exactly one issue"; }
grep -qx 'WOULD OPEN: Upstream: freeswitch 1.11.5' "$T/2.log" || fail "wrong Upstream title"
grep -q 'P-KUL-55' "$T/2.log" || fail "the issue does not point to the media server replacement"
pass "a pin one version back opens exactly one Upstream issue"

# 3. The same finding with its issue already open: nothing new.
echo '["Upstream: freeswitch 1.11.5"]' > "$T/open2.json"
run --advisories-fixture "$T/none.json" --open-titles-fixture "$T/open2.json" \
	--pretend-pin freeswitch=1.11.4 > "$T/3.log"
[ "$(opened "$T/3.log")" = 0 ] || { cat "$T/3.log"; fail "a duplicate was opened"; }
grep -q 'already open: Upstream: freeswitch 1.11.5' "$T/3.log" || fail "no 'already open' line"
pass "an open issue with the same title is not opened again"

# 4. Advisories.
run --advisories-fixture "$FX/advisories.json" --open-titles-fixture "$T/open.json" > "$T/4.log"
issue() { awk -v t="WOULD OPEN: $1" '$0==t{p=1} p{print} /^--- end of issue ---$/{if(p)exit}' "$T/4.log"; }
[ "$(opened "$T/4.log")" = 3 ] || { cat "$T/4.log"; fail "expected 3 Security issues"; }
issue "Security: GHSA-test-crit-0001 freeswitch" > "$T/crit"
[ -s "$T/crit" ] || fail "critical affected advisory: no issue"
grep -q 'For the owner' "$T/crit" || fail "critical advisory: no owner note"
grep -q 'Severity: \*\*critical\*\*' "$T/crit" || fail "critical advisory: severity"
grep -q 'GHSA-test-high-0002 (high) affects 1.11.5: no' "$T/4.log" || fail "the fixed advisory was not read"
if grep -q 'WOULD OPEN: Security: GHSA-test-high-0002' "$T/4.log"; then
	fail "an advisory fixed before our version was reported"
fi
issue "Security: GHSA-test-unrd-0003 freeswitch" > "$T/unrd"
grep -q 'could not be read. Check it by hand' "$T/unrd" || fail "unreadable range: no hand-check note"
if grep -q 'For the owner' "$T/unrd"; then fail "medium advisory carries the owner note"; fi
if grep -q 'GHSA-test-wdrn-0004' "$T/4.log"; then fail "a withdrawn advisory was considered"; fi
issue "Security: GHSA-test-sofi-0005 sofia-sip" > "$T/sofi"
[ -s "$T/sofi" ] || fail "an inclusive range with our version was not reported"
pass "advisories: affected critical with owner note, fixed one skipped, unreadable range flagged, withdrawn ignored"

# 5. A bad --pretend-pin is refused.
if run --advisories-fixture "$T/none.json" --pretend-pin 'freeswitch=1.11;x' > "$T/5.log" 2>&1; then
	fail "a malformed --pretend-pin was accepted"
fi
pass "a malformed --pretend-pin is refused"
