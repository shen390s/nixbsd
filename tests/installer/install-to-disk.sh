#!/usr/bin/env bash
# Unit test for nixbsd-install-to-disk's option handling, runnable on Linux:
# FreeBSD tools are replaced by stubs, so no disk is touched. Checks which
# install path (prebuilt system or build) each set of options takes.
# Usage: tests/installer/install-to-disk.sh
set -u
repo="$(cd "$(dirname "$0")/../.." && pwd)"
t="$(mktemp -d)"
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/etc"
echo /nix/store/prebuilt-base > "$t/etc/prebuilt-system"
sed "s|/etc/nixbsd/prebuilt-system|$t/etc/prebuilt-system|" \
  "$repo/modules/installer/tools/nixbsd-install-to-disk.sh" > "$t/itd.sh"

for tool in gpart newfs_msdos newfs mount swapctl glabel nix-store; do
  printf '#!/bin/sh\nexit 0\n' > "$t/bin/$tool"
done
cat > "$t/bin/nixos-generate-config" <<'EOF'
#!/bin/sh
mkdir -p "$2/etc/nixos"
echo "{ generated = true; }" > "$2/etc/nixos/configuration.nix"
echo "{ }" > "$2/etc/nixos/hardware-configuration.nix"
EOF
printf '#!/bin/sh\necho "STUB nixos-install $*"\n' > "$t/bin/nixos-install"
printf '#!/bin/sh\necho "  extra = 1;" >> "$1"\n' > "$t/bin/append-editor"
chmod +x "$t/bin/"*
echo "{ mine = true; }" > "$t/my-config.nix"

failures=0
# check NAME EXPECTED-REGEX [OPTIONS...]
check() {
  local name="$1" expect="$2"; shift 2
  local out
  out="$(PATH="$t/bin:$PATH" bash "$t/itd.sh" --yes --mount-point "$t/mnt-$name" "$@" /dev/null 2>&1)"
  if grep -qE "$expect" <<<"$out"; then
    echo "ok   $name"
  else
    echo "FAIL $name: expected /$expect/"
    sed 's/^/     /' <<<"$out" | tail -n 8
    failures=$((failures + 1))
  fi
}

prebuilt='STUB nixos-install --root \S+ --system /nix/store/prebuilt-base'
built='STUB nixos-install --root \S+$'
check plain            "$prebuilt"
check config           "$built" --config "$t/my-config.nix"
EDITOR=true check edit-unchanged "$prebuilt" --edit
EDITOR="$t/bin/append-editor" check edit-changed "$built" --edit
check missing-config   "cannot read configuration file" --config "$t/missing.nix"
check explicit-system  'STUB nixos-install --root \S+ --system /nix/store/other' \
  --config "$t/my-config.nix" --system /nix/store/other

exit $((failures > 0))
