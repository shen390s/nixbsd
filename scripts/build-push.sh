#!/usr/bin/env bash
# Build flake outputs and push their closures to an attic binary cache, so
# installs and CI can fetch them instead of building.
#
# Usage: scripts/build-push.sh [INSTALLABLE...]
#   Default installables: the ISO and the `base` system it installs.
# Environment:
#   ATTIC_SERVER      attic server name from `attic login` (default: nixbsd)
#   ATTIC_CACHE       cache name on that server (default: nixbsd)
#   ATTIC_ENDPOINT    with ATTIC_TOKEN_FILE: server URL to log in to
#   ATTIC_TOKEN_FILE  file holding a push token; runs `attic login` first
set -u
cd "$(dirname "$0")/.." || exit 1
server=${ATTIC_SERVER:-nixbsd}
cache=${ATTIC_CACHE:-nixbsd}
attic=(nix run --accept-flake-config nixpkgs#attic-client --)

if [ $# -eq 0 ]; then
  set -- .#images.freebsd-x86_64.iso.isoImage .#images.freebsd-x86_64.base.toplevel
fi

if [ -n "${ATTIC_TOKEN_FILE:-}" ]; then
  "${attic[@]}" login "$server" "${ATTIC_ENDPOINT:?ATTIC_ENDPOINT is required with ATTIC_TOKEN_FILE}" \
    "$(cat "$ATTIC_TOKEN_FILE")" || { echo "attic login failed" >&2; exit 1; }
fi

rc=0
for installable in "$@"; do
  echo "==> building $installable"
  if ! out=$(nix build --accept-flake-config --no-link --print-out-paths "$installable"); then
    echo "==> build failed: $installable" >&2
    rc=1
    continue
  fi
  echo "==> pushing closure of $out to $server:$cache"
  # shellcheck disable=SC2086
  if ! nix-store -qR $out | "${attic[@]}" push "$server:$cache" --stdin; then
    echo "==> push failed: $installable" >&2
    rc=1
  fi
done
exit $rc
