#!/usr/bin/env bash
# Install the built packages in a fresh debian:trixie container (run as root)
# and check that FreeSWITCH starts with every module of modules.conf and
# shuts down cleanly. Usage: scripts/smoke-test.sh [package dir, default out/]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKGS="$(cd "${1:-$ROOT/out}" && pwd)"
. "$ROOT/versions.env"
export DEBIAN_FRONTEND=noninteractive
fail() { echo "SMOKE TEST FAILED: $*" >&2; exit 1; }

shopt -s nullglob
debs=()
for f in "$PKGS"/*.deb; do
	case "$f" in *-dbg_*|*-dbgsym_*) continue ;; esac
	debs+=("$f")
done
shopt -u nullglob
[ "${#debs[@]}" -gt 0 ] || fail "no packages in $PKGS"

echo "==> apt install of ${#debs[@]} packages"
apt-get update
apt-get install -y --no-install-recommends "${debs[@]}"

echo "==> freeswitch -version"
version="$(freeswitch -version)"
echo "$version"
grep -q "FreeSWITCH version: ${FREESWITCH_VERSION}-" <<<"$version" || fail "freeswitch -version does not report $FREESWITCH_VERSION"

echo "==> Configuration: vanilla, with exactly our modules"
mods=()
while read -r line; do
	case "$line" in ''|'#'*) continue ;; esac
	mods+=("${line##*/}")
done < "$ROOT/modules.conf"
rm -rf /etc/freeswitch
cp -a /usr/share/freeswitch/conf/vanilla /etc/freeswitch
{
	echo '<configuration name="modules.conf" description="Modules">'
	echo '  <modules>'
	for m in "${mods[@]}"; do echo "    <load module=\"$m\"/>"; done
	echo '  </modules>'
	echo '</configuration>'
} > /etc/freeswitch/autoload_configs/modules.conf.xml
# A CI container has no IPv6 and no way out to a STUN server: listen on
# IPv4 loopback, drop the IPv6 SIP profiles, set the external addresses.
sed -i 's|<param name="listen-ip" value="[^"]*"/>|<param name="listen-ip" value="127.0.0.1"/>|' \
	/etc/freeswitch/autoload_configs/event_socket.conf.xml
rm -rf /etc/freeswitch/sip_profiles/*ipv6*
sed -i -e 's|cmd="stun-set" data="external_rtp_ip=[^"]*"|cmd="set" data="external_rtp_ip=127.0.0.1"|' \
	-e 's|cmd="stun-set" data="external_sip_ip=[^"]*"|cmd="set" data="external_sip_ip=127.0.0.1"|' \
	/etc/freeswitch/vars.xml
# mod_xml_curl refuses to load without a binding URL (the gateway sets one).
cat > /etc/freeswitch/autoload_configs/xml_curl.conf.xml <<'XML'
<configuration name="xml_curl.conf" description="cURL XML Gateway">
  <bindings>
    <binding name="smoke-test">
      <param name="gateway-url" value="http://127.0.0.1:9/unused" bindings="directory"/>
    </binding>
  </bindings>
</configuration>
XML

echo "==> Starting FreeSWITCH"
freeswitch -nonat -nc -nf -u root -g root > /tmp/freeswitch.out 2>&1 &
fspid=$!
ready=false
for _ in $(seq 1 60); do
	if fs_cli -x 'status' 2>/dev/null | grep -q 'UP'; then ready=true; break; fi
	kill -0 "$fspid" 2>/dev/null || break
	sleep 1
done
$ready || { tail -50 /tmp/freeswitch.out; tail -50 /var/log/freeswitch/freeswitch.log 2>/dev/null || true; fail "FreeSWITCH did not come up"; }

echo "==> Modules"
# The event socket answers as soon as mod_event_socket is loaded, while the
# modules after it in modules.conf.xml may still be loading, and "show modules"
# reads the core database, which is written asynchronously. Check again for up
# to 30 s; every module must be there in the end.
for attempt in $(seq 1 30); do
	loaded="$(fs_cli -x 'show modules')"
	missing=()
	for m in "${mods[@]}"; do
		[ "$(fs_cli -x "module_exists $m" | tr -d '[:space:]')" = "true" ] || missing+=("$m")
		grep -q "$m" <<<"$loaded" || missing+=("$m (show modules)")
	done
	[ "${#missing[@]}" -eq 0 ] && break
	[ "$attempt" -lt 30 ] && sleep 1
done
[ "${#missing[@]}" -eq 0 ] || fail "modules not loaded after 30 s: ${missing[*]}"
[ "$attempt" -eq 1 ] || echo "all modules listed after $attempt checks"
echo "all ${#mods[@]} modules loaded"
[ "$(fs_cli -x 'module_exists mod_conference' | tr -d '[:space:]')" = "true" ] || fail "module_exists mod_conference is not true"

echo "==> Shutdown"
fs_cli -x 'fsctl shutdown' >/dev/null 2>&1 || true
for _ in $(seq 1 30); do
	kill -0 "$fspid" 2>/dev/null || break
	sleep 1
done
if kill -0 "$fspid" 2>/dev/null; then fail "FreeSWITCH did not shut down within 30 s"; fi
wait "$fspid" && rc=0 || rc=$?
[ "$rc" -eq 0 ] || { tail -30 /tmp/freeswitch.out; fail "FreeSWITCH exited with $rc"; }
echo "SMOKE TEST PASSED"
