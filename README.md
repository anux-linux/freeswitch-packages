# freeswitch-packages

Build recipe for the Debian 13 (trixie, amd64) packages of FreeSWITCH, sofia-sip and spandsp
that Kulturtelefon's media servers install. SignalWire retired its public FreeSWITCH package
repository at the end of 2026, so we build the packages ourselves from pinned upstream release
tags, with only the modules and sounds we use.

This repository holds the recipe: pins, patches, scripts and the workflows. A release tag
publishes the packages to a public apt repository in Google Artifact Registry (see "Install" and
"Publish"). Plan: `docs/plans/plans/freeswitch-own-packages-plan.md` in kulturtelefon-proxy (Linear project
P-KUL-62).

## What is built

| Source | Upstream tag | Commit | Our version |
|---|---|---|---|
| [sofia-sip](https://github.com/freeswitch/sofia-sip) | v1.13.20 | `32d723dd1877f00ac8fa119b2544a97c460593e2` | `1.13.20+kt1-1` |
| [spandsp](https://github.com/freeswitch/spandsp) | v3.1.2 | `8a1ca58291c9d8bd2f5adf1f86f1e2d56f7b3b0d` | `3.1.2+kt1-1` |
| [FreeSWITCH](https://github.com/signalwire/freeswitch) | v1.11.5 | `4bd5e8085484b876ef69813d75bc73bbebf660cb` | `1.11.5+kt1-1` |
| [freeswitch-sounds](https://github.com/freeswitch/freeswitch-sounds) music | music-1.0.52 | SHA-256 in `sounds.sha256` | `1.0.52+kt1-1`, not published |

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
- **FreeSWITCH's default music on hold (`freeswitch-music-default`) is not published** (owner,
  2027-01-02). It is replaced by Kulturtelefon's own music (Linear KUL-1051, FP-10).
  `scripts/build-music.sh` still builds it locally, but the workflows neither build nor publish it.
  The conference Wartemusik does not come from this package: the gateway plays the URL the website
  sends. This package only feeds `local_stream://moh`, which the vanilla configuration plays when
  a call is put on hold by SIP; until FP-10 that is silence.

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
| freeswitch-music-default | 1.0.52 | not published | fs1 keeps its own |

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

GitHub Actions (`.github/workflows/build.yml`) runs on every push to `main`, on pull requests, on
demand, and for a release tag as the first stage of `publish.yml`. It uses a clean `debian:trixie` container, has no secrets and only
`contents: read`, and every action is pinned by commit.

- **build:** sofia-sip, then spandsp, then FreeSWITCH against those two.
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
```

The results are in `out/`. Run `scripts/smoke-test.sh out` in a second, fresh container and
`scripts/test-recipe.sh` in the builder.

## Licences and source

| Package | Licence |
|---|---|
| FreeSWITCH | MPL 1.1; individual files under BSD, MIT, ISC, curl, LGPL and GPL-2+ terms (see `debian/copyright` in the source package) |
| sofia-sip | LGPL-2.1+ |
| spandsp | LGPL-2.1 (library); the test suite is GPL-2 and is not packaged |

The packages also link Debian's own libraries, such as libsndfile, libshout, mpg123, lame, libopus,
libcurl and libmemcached, under their own licences.

The complete corresponding source of every build is the `sources` artifact of its workflow run.
For every published build it is attached to the GitHub release of its tag, which is kept.

## Install

The repository is public; apt needs no login.

| | |
|---|---|
| Repository | `https://europe-west3-apt.pkg.dev/projects/kulturtelefon`, suite `freeswitch`, component `main` |
| Signing key | `https://europe-west3-apt.pkg.dev/doc/repo-signing-key.gpg` (Google's Artifact Registry key, fingerprint `35BA A0B3 3E9E B396 F59C  A838 C0BA 5CE6 DC63 15A3`, checked 2027-01-02) |

```bash
curl -fsSL https://europe-west3-apt.pkg.dev/doc/repo-signing-key.gpg \
  | gpg --dearmor -o /usr/share/keyrings/kt-freeswitch.gpg
echo "deb [signed-by=/usr/share/keyrings/kt-freeswitch.gpg] https://europe-west3-apt.pkg.dev/projects/kulturtelefon freeswitch main" \
  > /etc/apt/sources.list.d/kt-freeswitch.list
apt-get update
apt-get install freeswitch=1.11.5+kt1-1
```

The key is shared by every Artifact Registry apt repository in that region: it proves that a file
came from Artifact Registry, not from this repository. The Ansible role (FP-04) pins the versions
it installs and keeps the key fingerprint, not a copy fetched at run time.

## Publish

1. Bump the pins or `*_KT` in `versions.env`, merge the change to `main`.
2. Tag the merged commit `v<FREESWITCH_VERSION>+kt<FREESWITCH_KT>`, for example `v1.11.5+kt1`, and
   push the tag.
3. `publish.yml` checks that the tag matches `versions.env`, runs the build and the tests, and then
   waits for a person to approve the environment `publish`.
4. After the approval it uploads the binary packages (`scripts/publish.sh`) and creates the GitHub
   release of the tag with the source packages and both checksum lists.

Rules:

- **A tag publishes once.** If the `freeswitch` package of the tag's version is already in the
  repository, the upload fails, and so does a second release of the same tag.
- **Unchanged packages are skipped.** A package whose name and version are already there (a library
  that a FreeSWITCH-only rebuild does not change) is not uploaded again. Artifact
  Registry never overwrites a version.
- **`freeswitch` is uploaded last.** A run that failed halfway can be started again: it skips what
  is already there.
- Only the job in the environment `publish` of a `v*` tag of this repository can upload. The
  service account it impersonates can write to the repository `freeswitch` and nothing else; there
  is no key. Setup, cost and cleanup: [`docs/gcp-setup.md`](docs/gcp-setup.md).

## Upstream check

`upstream-check.yml` runs every Monday at 05:23 UTC (`scripts/upstream-check.py`). For FreeSWITCH,
sofia-sip and spandsp it compares the pin in `versions.env` with the newest upstream release tag
(`vX.Y.Z` only) and reads the published security advisories of the upstream repository. Each
finding is one issue in this repository:

- `Upstream: <component> <version>`: a newer release exists.
- `Security: <GHSA id> <component>`: an advisory whose affected range includes our version, or
  whose range cannot be read (the issue then asks for a check by hand). A critical or high one
  carries a note for the owner: wait for the media server replacement (D-6), or rebuild fs1 in
  place in a night window.

An issue is not opened again while one with the same title is open; a closed one is opened again at
the next run if the finding still stands. Every issue points to the rebuild path: bump the pin or
add a patch (see Versions and Patches), publish, prove it on the test copy, and put it into
production only by replacing the media server. Debian security updates of the libraries we link
against come with the servers' normal Debian updates and are not checked here.

- **Test the issue path:** run the workflow by hand with `pretend_pin`, for example
  `freeswitch=1.11.4`. It opens a real `Upstream:` issue; a second run opens none. Close the issue
  afterwards.
- **Offline tests:** `scripts/test-upstream-check.sh` (invented fixtures in `tests/upstream/`). A
  pull request that touches the check runs them and one real lookup without opening issues.
