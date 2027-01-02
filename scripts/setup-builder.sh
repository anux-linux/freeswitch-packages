#!/usr/bin/env bash
# Install the tools the build needs into a debian:trixie container (run as root).
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
	build-essential ca-certificates curl devscripts equivs git \
	lsb-release pkg-config xz-utils
git config --global --add safe.directory '*'
