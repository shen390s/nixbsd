#!/bin/sh
# nixbsd-install-to-disk — Partition, format, and install NixBSD to a disk.
#
# Usage: nixbsd-install-to-disk /dev/ada0
#
# This script automates the full installation process:
#   1. Destroy any existing partition table
#   2. Create GPT with EFI System Partition + UFS root
#   3. Format both partitions
#   4. Mount to /mnt
#   5. Run nixos-generate-config --root /mnt
#   6. Run nixos-install --root /mnt
#
# Designed for use in the NixBSD live ISO environment.

set -e

usage() {
  echo "Usage: nixbsd-install-to-disk <disk-device>"
  echo ""
  echo "Example: nixbsd-install-to-disk /dev/ada0"
  echo "         nixbsd-install-to-disk /dev/vtbd0"
  echo ""
  echo "Options:"
  echo "  --yes           Skip confirmation prompt"
  echo "  --no-install    Only partition and generate config, don't run nixos-install"
  echo "  --mount-point   Mount point (default: /mnt)"
  echo "  --system PATH   Install this prebuilt system store path (fetched from"
  echo "                  the binary cache) instead of building the generated config"
  echo "  --build         Build the generated configuration even if the ISO"
  echo "                  provides a prebuilt system ($PREBUILT_FILE)"
  echo "  --edit          Open configuration.nix in \$EDITOR (default: vi) before"
  echo "                  installing. Asked interactively unless --yes is given."
  echo "  --config FILE   Use FILE as configuration.nix instead of the generated one"
  echo "  --help          Show this help"
  echo ""
  echo "A configuration.nix that differs from the generated one is built with"
  echo "nixos-install instead of installing the prebuilt system. That is a native"
  echo "build unless the configuration cross-compiles on a Linux builder (see the"
  echo "nixpkgs.buildPlatform comment in the generated file)."
  exit 0
}

PREBUILT_FILE="/etc/nixbsd/prebuilt-system"
DISK=""
YES=0
NO_INSTALL=0
MOUNT_POINT="/mnt"
SYSTEM=""
FORCE_BUILD=0
EDIT=""
CONFIG_FILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h)
      usage
      ;;
    --yes|-y)
      YES=1
      ;;
    --no-install)
      NO_INSTALL=1
      ;;
    --mount-point)
      shift
      MOUNT_POINT="$1"
      ;;
    --system)
      shift
      SYSTEM="$1"
      ;;
    --build)
      FORCE_BUILD=1
      ;;
    --edit)
      EDIT=1
      ;;
    --config)
      shift
      CONFIG_FILE="$1"
      ;;
    /dev/*)
      DISK="$1"
      ;;
    *)
      echo "Error: unknown argument '$1'" >&2
      exit 1
      ;;
  esac
  shift
done

if [ -z "$DISK" ]; then
  echo "Error: no disk device specified." >&2
  echo "" >&2
  echo "Available disks:" >&2
  # List available disk devices
  if command -v geom >/dev/null 2>&1; then
    geom disk list 2>/dev/null | grep -E "^Geom name:|Mediasize:" | paste - - || true
  elif [ -d /dev ]; then
    ls /dev/ada* /dev/da* /dev/vtbd* /dev/nvd* 2>/dev/null | grep -v '[ps][0-9]' || true
  fi
  echo "" >&2
  echo "Usage: nixbsd-install-to-disk /dev/<disk>" >&2
  exit 1
fi

# Verify the disk exists
if [ ! -e "$DISK" ]; then
  echo "Error: disk device '$DISK' does not exist." >&2
  exit 1
fi

# Refuse to touch a disk that is in use. Partitions can be mounted or used
# for swap under their raw name (da0p2) or a GEOM label (gpt/nixos,
# ufs/nixos, msdosfs/ESP), so collect every name that refers to the disk.
DISK_NAME="${DISK#/dev/}"
disk_aliases() {
  echo "$DISK_NAME"
  gpart show "$DISK_NAME" >/dev/null 2>&1 || return 0
  # (if-statements, not `[ ] && ...`: under set -e a false test as the last
  # command of a loop makes the whole script exit.)
  gpart list "$DISK_NAME" 2>/dev/null | while read -r _ key name; do
    if [ "$key" = "Name:" ] && [ "$name" != "$DISK_NAME" ]; then echo "$name"; fi
  done
  glabel status -s 2>/dev/null | while read -r label _ component; do
    case "$component" in
      "$DISK_NAME"|"$DISK_NAME"[ps]*) echo "$label" ;;
    esac
  done
}
in_use=""
for alias in $(disk_aliases); do
  in_use="$in_use$(mount -p 2>/dev/null | while read -r dev mp _; do
    if [ "$dev" = "/dev/$alias" ]; then printf '\n  %s mounted on %s' "$dev" "$mp"; fi
  done)"
  in_use="$in_use$(swapctl -l 2>/dev/null | while read -r dev _; do
    if [ "$dev" = "/dev/$alias" ]; then printf '\n  %s used as swap' "$dev"; fi
  done)"
done
if [ -n "$in_use" ]; then
  echo "Error: $DISK is in use:" >&2
  echo "${in_use#?}" >&2
  echo "Unmount it first, e.g.: umount $MOUNT_POINT/boot $MOUNT_POINT" >&2
  echo "(and swapoff any swap on it). Nothing was changed." >&2
  exit 1
fi

# Check --config before destroying anything
if [ -n "$CONFIG_FILE" ] && [ ! -r "$CONFIG_FILE" ]; then
  echo "Error: cannot read configuration file '$CONFIG_FILE'." >&2
  exit 1
fi

# Confirmation
if [ "$YES" -eq 0 ]; then
  echo "WARNING: This will DESTROY all data on $DISK!"
  echo ""
  echo "The following partition layout will be created:"
  echo "  p1: EFI System Partition (ESP) - 512 MB, FAT, label=ESP"
  echo "  p2: Root filesystem           - remainder, UFS, label=nixos"
  echo ""
  printf "Type 'yes' to continue: "
  read -r answer
  if [ "$answer" != "yes" ]; then
    echo "Aborted."
    exit 1
  fi
fi

if gpart show "$DISK_NAME" >/dev/null 2>&1; then
  echo "==> Destroying existing partition table on $DISK..."
  gpart destroy -F "$DISK"
fi

echo "==> Creating GPT partition table on $DISK..."
gpart create -s gpt "$DISK"

echo "==> Creating EFI System Partition (512 MB)..."
gpart add -t efi -s 512m -l ESP "$DISK"

echo "==> Creating UFS root partition (remaining space)..."
gpart add -t freebsd-ufs -l nixos "$DISK"

# Determine partition device names
# For ada0 -> ada0p1, ada0p2; for vtbd0 -> vtbd0p1, vtbd0p2
ESP_DEV="${DISK}p1"
ROOT_DEV="${DISK}p2"

echo "==> Formatting ESP ($ESP_DEV) as FAT..."
newfs_msdos -L ESP "$ESP_DEV"

echo "==> Formatting root partition ($ROOT_DEV) as UFS..."
newfs -U -L nixos "$ROOT_DEV"

echo "==> Mounting filesystems at $MOUNT_POINT..."
mkdir -p "$MOUNT_POINT"
mount "$ROOT_DEV" "$MOUNT_POINT"
mkdir -p "$MOUNT_POINT/boot"
mount -t msdosfs "$ESP_DEV" "$MOUNT_POINT/boot"

echo "==> Filesystems mounted:"
echo "  $ROOT_DEV -> $MOUNT_POINT"
echo "  $ESP_DEV  -> $MOUNT_POINT/boot"
echo ""

echo "==> Running nixos-generate-config --root $MOUNT_POINT..."
nixos-generate-config --root "$MOUNT_POINT"

CONF="$MOUNT_POINT/etc/nixos/configuration.nix"
GENERATED_CONF="$(mktemp)"
trap 'rm -f "$GENERATED_CONF"' EXIT
cp "$CONF" "$GENERATED_CONF"

echo ""
echo "==> Generated configuration files:"
echo "  $CONF"
echo "  $MOUNT_POINT/etc/nixos/hardware-configuration.nix"
echo ""

if [ -n "$CONFIG_FILE" ]; then
  echo "==> Using $CONFIG_FILE as configuration.nix"
  cp "$CONFIG_FILE" "$CONF"
fi

# Offer to edit the configuration in interactive runs.
if [ -z "$EDIT" ] && [ "$YES" -eq 0 ] && [ "$NO_INSTALL" -eq 0 ] && [ -t 0 ]; then
  printf "Edit %s before installing? [y/N] " "$CONF"
  read -r answer
  case "$answer" in
    y|Y|yes|YES) EDIT=1 ;;
  esac
fi

if [ "$EDIT" = 1 ]; then
  ${EDITOR:-vi} "$CONF"
fi

CONF_CHANGED=0
cmp -s "$CONF" "$GENERATED_CONF" || CONF_CHANGED=1

if [ "$NO_INSTALL" -eq 1 ]; then
  echo "Skipping nixos-install (--no-install specified)."
  echo ""
  echo "To complete installation manually:"
  echo "  1. Edit $MOUNT_POINT/etc/nixos/configuration.nix"
  echo "  2. Run: nixos-install --root $MOUNT_POINT"
  exit 0
fi

if [ -z "$SYSTEM" ] && [ "$CONF_CHANGED" -eq 1 ]; then
  # The prebuilt system does not contain the user's changes.
  FORCE_BUILD=1
  echo "==> configuration.nix was changed; building it instead of installing"
  echo "    the prebuilt system. Unless it cross-compiles on a Linux builder"
  echo "    (nixpkgs.buildPlatform), this is a native build that needs several"
  echo "    GB of RAM and can take hours."
fi

if [ -z "$SYSTEM" ] && [ "$FORCE_BUILD" -eq 0 ] && [ -r "$PREBUILT_FILE" ]; then
  SYSTEM=$(head -n 1 "$PREBUILT_FILE")
fi

if [ -n "$SYSTEM" ]; then
  echo "==> Installing prebuilt system $SYSTEM"
  echo "    (fetched from the binary cache; the generated configuration.nix"
  echo "    is not used until you run nixos-rebuild. Use --build to build it now.)"
  # Fetch the closure into the target store first. nix has been seen to
  # crash intermittently while substituting many paths in parallel on
  # FreeBSD; a retry resumes from the paths that already arrived.
  attempt=1
  until nix-store --store "$MOUNT_POINT" --realise "$SYSTEM" >/dev/null; do
    if [ "$attempt" -ge 3 ]; then
      echo "Error: could not fetch $SYSTEM after $attempt attempts." >&2
      echo "Check the binary cache, or rerun with --build to build from source." >&2
      exit 1
    fi
    attempt=$((attempt + 1))
    echo "==> Fetch failed, retrying (attempt $attempt of 3)..."
  done
  echo "==> Running nixos-install --root $MOUNT_POINT --system $SYSTEM..."
  nixos-install --root "$MOUNT_POINT" --system "$SYSTEM"
else
  echo "==> Running nixos-install --root $MOUNT_POINT..."
  nixos-install --root "$MOUNT_POINT"
fi

echo ""
echo "==> Installation complete!"
echo ""
echo "You can now reboot into your new NixBSD system."
# FreeBSD's umount has no -R; unmount the ESP before the root.
echo "  # umount $MOUNT_POINT/boot $MOUNT_POINT"
echo "  # reboot"
