# freeswitch-packages

Build recipe for the Debian 13 (trixie, amd64) packages of FreeSWITCH, sofia-sip and spandsp
that Kulturtelefon's media servers install. SignalWire retired its public FreeSWITCH package
repository at the end of 2026, so we build the packages ourselves from pinned upstream release
tags, with only the modules and sounds we use.

This repository holds the recipe only: pins, patches, scripts and the workflow. The packages are
workflow artifacts; publishing them to the apt repository is a separate step (Linear FP-03).
Plan: `docs/plans/plans/freeswitch-own-packages-plan.md` in kulturtelefon-proxy (Linear project
P-KUL-62).

## What is built

| Source | Upstream tag | Commit | Our version |
|---|---|---|---|
| [sofia-sip](https://github.com/freeswitch/sofia-sip) | v1.13.20 | `32d723dd1877f00ac8fa119b2544a97c460593e2` | `1.13.20+kt1-1` |
| [spandsp](https://github.com/freeswitch/spandsp) | v3.1.2 | `8a1ca58291c9d8bd2f5adf1f86f1e2d56f7b3b0d` | `3.1.2+kt1-1` |
| [FreeSWITCH](https://github.com/signalwire/freeswitch) | v1.11.5 | `4bd5e8085484b876ef69813d75bc73bbebf660cb` | `1.11.5+kt1-1` |
| [freeswitch-sounds](https://github.com/freeswitch/freeswitch-sounds) music | music-1.0.52 | SHA-256 in `sounds.sha256` | `1.0.52+kt1-1` |

`versions.env` holds the pins; it is the single place to change a version. FreeSWITCH 1.11.5
requires sofia-sip 1.13.20 or later and spandsp 3.1.1 or later. We build the newest release tag of
each (spandsp v3.1.2 adds a byte-order fix on top of 3.1.1).

**FreeSWITCH packages:** the core (`freeswitch`, `libfreeswitch1`, `libfreeswitch-dev`,
`freeswitch-systemd`, `freeswitch-timezones`, `freeswitch-doc`), the configuration sets
(`freeswitch-conf-*`), the language files (`freeswitch-lang-*`) and one package per module in
`modules.conf`:

- Used by the gateway and the Ansible role: mod_sofia, mod_conference, mod_xml_curl,
  mod_dialplan_xml, mod_dptools, mod_hash, mod_http_cache, mod_shout, mod_sndfile,
  mod_tone_stream, mod_event_socket, mod_commands, mod_opus, mod_spandsp, mod_g729, mod_logfile,
  mod_console.
- Buffer: mod_local_stream, mod_db, mod_native_file, mod_say_en, mod_memcache.

Not built:

- The metapackages (`freeswitch-meta-*`) and `freeswitch-all`: they depend on modules we do not
  build and could never be installed. Install the packages by name.
- The Python and Perl bindings of the event socket library (`python-esl`, `libesl-perl`): the
  gateway speaks the event socket protocol over TCP.
- libks and signalwire-c: only mod_verto and mod_signalwire need them.
- English sound prompts (owner decision D-8).

**mod_g729 is passthrough only.** FreeSWITCH's mod_g729 transcodes only with the old commercial
G.729 library in `libs/libg729`, which is not part of the source. Without it, the module is built
as upstream builds it: it passes G.729 between two G.729 legs and cannot decode or mix it. No GPL
library is involved.

**Debug symbols** (`*-dbg`, `*-dbgsym`) are built too, and kept apart in the `debug-symbols`
artifact.

## Versions

Our version is `<upstream>+kt<N>-1`. `N` is the build number in `versions.env` (`*_KT`).

- Bump `N` whenever a rebuild of the same upstream version changes anything: a patch, the module
  list, the recipe. The new package then sorts above the one on the servers.
- A new upstream version starts again at `N=1`.

`+kt` sorts above the bare upstream version, so every `(>= 1.13.20)` dependency in upstream's
packaging is met by `1.13.20+kt1`. A `~kt` suffix would sort below it and break the build.

Compared with what fs1 ran at the FP-01 inventory (2027-01-01), by `dpkg --compare-versions`:

| Package | fs1 (SignalWire) | Ours | Order |
|---|---|---|---|
| freeswitch | `1.11.1-release-26476433763-c2c59645f6` | `1.11.5+kt1-1` | ours is newer |
| libsofia-sip-ua0 | 1.13.17 | `1.13.20+kt1-1` | ours is newer |
| spandsp | `libspandsp3` 3.0.0 | `libspandsp4` `3.1.2+kt1-1` | different package name (SONAME bump); apt does not replace one with the other |
| freeswitch-music-default | 1.0.52 | `1.0.52+kt1-1` | ours is newer |

Because ours are newer, apt would upgrade fs1 to them once our repository is configured there.
FP-04 therefore holds every FreeSWITCH, sofia-sip and spandsp package on fs1 before it adds our
source and pin.

## Patches

`patches/<source>/*.patch` are applied on top of the pinned tag, in file name order. They are added
to `debian/patches` of the source package, so they are part of the published source. Each patch
names its upstream commit or advisory in its header. A patch that does not apply fails the build.
This is how a fix that exists only as an upstream commit gets built. Bump `N` with every patch
change.

There are no patches yet.

## Build

GitHub Actions (`.github/workflows/build.yml`) runs on every push to `main`, on tags `v*`, on pull
requests and on demand. It uses a clean `debian:trixie` container, has no secrets and only
`contents: read`, and every action is pinned by commit.

- **build:** sofia-sip, then spandsp, then FreeSWITCH against those two, then the music package.
  Artifacts (kept 14 days):
  - `packages`: binary packages and `SHA256SUMS`.
  - `sources`: `.dsc`, `.orig.tar.xz`, `.debian.tar.xz` and `SHA256SUMS`.
  - `debug-symbols`.
- **smoke-test:** installs every package from `packages` in a fresh `debian:trixie` container
  with `apt install`. Then it checks that `freeswitch -version` reports 1.11.5, starts FreeSWITCH
  with the vanilla configuration and exactly the modules of `modules.conf`, checks every module
  with `module_exists` and `show modules`, and shuts it down cleanly. The test adapts the vanilla
  configuration to the container: IPv4 loopback for the event socket, no IPv6 SIP profiles, no
  STUN, and an unused binding URL for mod_xml_curl.
- **recipe-tests:** checks that a tag that no longer points at its pinned commit fails the build,
  that a patch that does not apply fails the build, and that a patch that applies ends up in the
  source package of a build with a bumped `N`.

The FreeSWITCH source tarball follows upstream's `debian/util.sh`: the pinned tree with the version
set, without the files upstream marks `debian-ignore` or `dfsg-nonfree`. It leaves out upstream's
download of the pocketsphinx, sphinxbase and siren tarballs, which no module we build needs. Every
source is fetched by commit, and every download is checked against a SHA-256 in `sounds.sha256`.
The music checksums were taken from the release assets on 2027-01-01.

Locally, as root in a `debian:trixie` container with this repository as the working directory:

```bash
scripts/setup-builder.sh
scripts/build-library.sh sofia-sip
scripts/build-library.sh spandsp
scripts/build-freeswitch.sh
scripts/build-music.sh
```

The results are in `out/`. Run `scripts/smoke-test.sh out` in a second, fresh container and
`scripts/test-recipe.sh` in the builder.

## Licences and source

| Package | Licence |
|---|---|
| FreeSWITCH | MPL 1.1; individual files under BSD, MIT, ISC, curl, LGPL and GPL-2+ terms (see `debian/copyright` in the source package) |
| sofia-sip | LGPL-2.1+ |
| spandsp | LGPL-2.1 (library); the test suite is GPL-2 and is not packaged |
| freeswitch-music-default | public domain recordings from Musopen |

The packages also link Debian's own libraries, such as libsndfile, libshout, mpg123, lame, libopus,
libcurl and libmemcached, under their own licences.

The complete corresponding source of every build is the `sources` artifact of its workflow run.
With FP-03 it is also attached to the GitHub release of each published build.
