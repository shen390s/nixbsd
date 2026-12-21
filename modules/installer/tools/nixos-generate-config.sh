#! @runtimeShell@
# shellcheck shell=bash
# Generate NixBSD configuration by detecting hardware and filesystems.
# Adapted from nixos-generate-config for FreeBSD/NixBSD systems.

set -euo pipefail

export PATH="@path@:$PATH"

outDir="/etc/nixos"
rootDir=""
force=0
noFilesystems=0
showHardwareConfig=0

usage() {
  cat <<EOF
Usage: nixos-generate-config [OPTIONS]

Generate NixBSD configuration files (configuration.nix and
hardware-configuration.nix) by inspecting the running system.

Options:
  --dir DIR         Write configuration files to DIR (default: /etc/nixos)
  --root DIR        Treat DIR as the root of the mounted system
  --force           Overwrite existing configuration.nix
  --no-filesystems  Skip filesystem detection
  --show-hardware-config
                    Print hardware config to stdout instead of writing files
  --help            Show this help message
EOF
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --help|-h)
      usage
      ;;
    --dir)
      shift
      outDir="$1"
      ;;
    --root)
      shift
      rootDir="${1%/}"  # strip trailing slash
      if [ "$rootDir" = "/" ]; then
        echo "Error: no need to specify '/' with --root, it is the default" >&2
        exit 1
      fi
      ;;
    --force)
      force=1
      ;;
    --no-filesystems)
      noFilesystems=1
      ;;
    --show-hardware-config)
      showHardwareConfig=1
      ;;
    *)
      echo "Error: unrecognized argument '$1'" >&2
      exit 1
      ;;
  esac
  shift
done

# --- Helper functions ---

# Print the GPT label of a partition device (e.g. /dev/da0p2 -> nixbsd), or
# nothing if it is not on a GPT disk, has no label, or the label is not a
# plain name usable as /dev/gpt/<label>.
gpt_label_of() {
  local name="${1#/dev/}"
  command -v gpart >/dev/null 2>&1 || return 0
  gpart list 2>/dev/null | {
    local scheme="" cur="" a b c
    while read -r a b c; do
      case "$a" in
        Geom) scheme=""; cur="" ;;          # "Geom name: da0"
        scheme:) scheme="$b" ;;             # "scheme: GPT"
        label:)                             # "label: nixbsd"
          if [ "$scheme" = "GPT" ] && [ "$cur" = "$name" ]; then
            case "$b" in
              ""|"(null)"|*[!A-Za-z0-9._-]*) ;;
              *) echo "$b" ;;
            esac
            return 0
          fi
          ;;
        *)
          [ "$b" = "Name:" ] && cur="$c"    # "1. Name: da0p2"
          ;;
      esac
    done
  }
}

# Find a stable device path for a given device.
# On FreeBSD, prefer /dev/gpt/*, /dev/ufsid/*, /dev/msdosfs/* over raw device nodes.
find_stable_dev_path() {
  local dev="$1"

  # If it's already a stable path, keep it
  case "$dev" in
    /dev/gpt/*|/dev/ufsid/*|/dev/msdosfs/*|/dev/zvol/*|/dev/label/*)
      echo "$dev"
      return
      ;;
  esac

  # Skip non-device paths
  if [ "${dev#/dev/}" = "$dev" ]; then
    echo "$dev"
    return
  fi

  # Try to find the device via GEOM labels
  # Check /dev/gpt/ first (GPT partition labels)
  if [ -d /dev/gpt ]; then
    for label in /dev/gpt/*; do
      if [ -e "$label" ] && [ "$(stat -f '%r' "$label" 2>/dev/null)" = "$(stat -f '%r' "$dev" 2>/dev/null)" ]; then
        echo "$label"
        return
      fi
    done
  fi

  # GEOM withers /dev/gpt/<label> while the partition is open through its
  # raw name (e.g. mounted as /dev/da0p2 on /mnt during installation), so
  # the scan above misses it. Read the label from the partition table
  # instead; /dev/gpt/<label> exists again on the next boot.
  local gpt_label
  gpt_label="$(gpt_label_of "$dev")"
  if [ -n "$gpt_label" ]; then
    echo "/dev/gpt/$gpt_label"
    return
  fi

  # Check /dev/ufsid/ (UFS filesystem IDs)
  if [ -d /dev/ufsid ]; then
    for label in /dev/ufsid/*; do
      if [ -e "$label" ] && [ "$(stat -f '%r' "$label" 2>/dev/null)" = "$(stat -f '%r' "$dev" 2>/dev/null)" ]; then
        echo "$label"
        return
      fi
    done
  fi

  # Check /dev/msdosfs/ (FAT filesystem labels)
  if [ -d /dev/msdosfs ]; then
    for label in /dev/msdosfs/*; do
      if [ -e "$label" ] && [ "$(stat -f '%r' "$label" 2>/dev/null)" = "$(stat -f '%r' "$dev" 2>/dev/null)" ]; then
        echo "$label"
        return
      fi
    done
  fi

  # Fallback to the raw device path
  echo "$dev"
}

# Escape special characters for Nix strings
nix_escape() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//\$/\\\$}"
  echo "$s"
}

# --- Hardware detection ---

detect_hardware() {
  local attrs=""
  local imports=""

  # Detect CPU architecture
  local arch
  arch="$(sysctl -n hw.machine_arch 2>/dev/null || echo "x86_64")"
  case "$arch" in
    amd64) arch="x86_64" ;;
    arm64|aarch64) arch="aarch64" ;;
  esac
  attrs="${attrs}  nixpkgs.hostPlatform = lib.mkDefault \"${arch}-freebsd\";\n"

  # Detect virtualization
  local vm_guest
  vm_guest="$(sysctl -n kern.vm_guest 2>/dev/null || echo "none")"
  case "$vm_guest" in
    xen)
      attrs="${attrs}\n  # Xen guest\n"
      ;;
    hv)
      attrs="${attrs}\n  # Hyper-V guest\n"
      ;;
    vmware)
      attrs="${attrs}\n  # VMware guest\n"
      ;;
    kvm)
      attrs="${attrs}\n  # KVM/QEMU guest\n"
      ;;
    bhyve)
      attrs="${attrs}\n  # Bhyve guest\n"
      ;;
    vbox)
      attrs="${attrs}\n  # VirtualBox guest\n"
      ;;
  esac

  # Detect if ZFS is in use (check for loaded module or active pools)
  if kldstat -q -m zfs 2>/dev/null || zpool list -H 2>/dev/null | grep -q .; then
    attrs="${attrs}\n  boot.supportedFilesystems = [ \"zfs\" ];\n"
  fi

  echo "$attrs"
}

# --- Filesystem detection ---

detect_filesystems() {
  if [ "$noFilesystems" -eq 1 ]; then
    return
  fi

  local fs_config=""

  # Parse mount output on FreeBSD
  # Format: /dev/ada0p2 on / (ufs, local, journaled, soft-updates)
  mount -p 2>/dev/null | while IFS=$'\t' read -r device mountpoint fstype options dump pass; do
    # mount -p gives fstab-style output: device mountpoint fstype options dump pass

    # Apply root prefix stripping
    if [ -n "$rootDir" ]; then
      case "$mountpoint" in
        "${rootDir}"*)
          mountpoint="${mountpoint#"$rootDir"}"
          [ -z "$mountpoint" ] && mountpoint="/"
          ;;
        *)
          continue
          ;;
      esac
    fi

    # Skip special/virtual filesystems
    case "$fstype" in
      devfs|fdescfs|procfs|linprocfs|linsysfs|tmpfs|nullfs)
        continue
        ;;
    esac

    # Skip /dev, /proc, /sys type mounts
    case "$mountpoint" in
      /dev|/dev/*|/proc|/proc/*|/sys|/sys/*)
        continue
        ;;
    esac

    # Find a stable device path
    local stable_dev
    if [ "$fstype" = "zfs" ]; then
      # For ZFS, use the dataset name directly
      stable_dev="$device"
    else
      stable_dev="$(find_stable_dev_path "$device")"
    fi

    cat <<NIXFS
  fileSystems."$(nix_escape "$mountpoint")" =
    { device = "$(nix_escape "$stable_dev")";
      fsType = "$fstype";
    };

NIXFS
  done

  # Detect swap devices
  if swapinfo -h 2>/dev/null | tail -n +2 | grep -q .; then
    echo "  swapDevices ="
    echo -n "    ["
    local first=1
    swapinfo -h 2>/dev/null | tail -n +2 | while read -r device _ _ _ _; do
      local stable_dev
      stable_dev="$(find_stable_dev_path "$device")"
      if [ "$first" -eq 1 ]; then
        first=0
      fi
      echo -n " { device = \"$(nix_escape "$stable_dev")\"; }"
    done
    echo " ];"
    echo ""
  else
    echo "  swapDevices = [ ];"
    echo ""
  fi
}

# --- Generate hardware-configuration.nix ---

generate_hardware_config() {
  local hw_attrs
  hw_attrs="$(detect_hardware)"

  cat <<EOF
# Do not modify this file!  It was generated by 'nixos-generate-config'
# and may be overwritten by future invocations.  Please make changes
# to /etc/nixos/configuration.nix instead.
{ config, lib, pkgs, modulesPath, ... }:

{
  imports = [ ];

$(echo -e "$hw_attrs")
$(detect_filesystems)}
EOF
}

# --- Generate configuration.nix ---

generate_configuration() {
  cat <<'EOF'
# Edit this configuration file to define what should be installed on
# your system. Help is available in the NixBSD documentation.
{ config, lib, pkgs, ... }:

{
  imports =
    [ # Include the results of the hardware scan.
      ./hardware-configuration.nix
    ];

  # Use the FreeBSD stand boot loader.
  boot.loader.stand-freebsd.enable = true;

  # networking.hostName = "nixbsd"; # Define your hostname.

  # Set your time zone.
  # time.timeZone = "America/New_York";

  # Define a user account. Don't forget to set a password with 'passwd'.
  # users.users.alice = {
  #   isNormalUser = true;
  #   extraGroups = [ "wheel" ]; # Enable 'sudo' for the user.
  # };

  # List packages installed in system profile.
  # environment.systemPackages = with pkgs; [
  #   vim
  #   git
  # ];

  # Enable the OpenSSH daemon.
  # services.sshd.enable = true;

  # Binary caches for NixBSD packages, tried before cache.nixos.org. Paths
  # are only found there if they were built the same way (see the
  # nixpkgs.buildPlatform comment below). Add your own cache and its public
  # key here, or set nixbsd.enableExtraSubstituters = false to use none.
  nixbsd.extraSubstituters = [ "https://attic.shenrs.eu/nixbsd" ];
  nixbsd.extraTrustedPublicKeys = [
    "nixbsd:j34fk3lP+zyZ+9cg78U10fx5cenTTZvEDhixxTzMbXE="
  ];

  # Offload builds to a remote builder over SSH. The SSH key must belong to
  # root, because the nix daemon makes the connection.
  #
  # By default this system is built natively, so the builder must run
  # FreeBSD/NixBSD (system = "x86_64-freebsd"). To cross-compile on a Linux
  # machine (e.g. NixOS) instead, also uncomment nixpkgs.buildPlatform below
  # and set system = "x86_64-linux".
  # nix.distributedBuilds = true;
  # nix.buildMachines = [
  #   {
  #     hostName = "builder.example.org";
  #     sshUser = "nixbuild";
  #     sshKey = "/root/.ssh/id_ed25519";
  #     system = "x86_64-freebsd";
  #     maxJobs = 4;
  #     speedFactor = 2;
  #     supportedFeatures = [ "big-parallel" ];
  #   }
  # ];
  # # Let the builder fetch dependencies from binary caches itself.
  # nix.settings.builders-use-substitutes = true;

  # Cross-compile this system on Linux instead of building it natively.
  # Every derivation is then a Linux build: this machine cannot build any
  # of them itself, so it needs a Linux builder above (system =
  # "x86_64-linux"). In exchange, store paths match those built on Linux with
  # `nix build .#images.freebsd-x86_64.<name>` and pushed to the binary
  # cache, so most of the system is downloaded rather than built, and
  # native-only build failures (package test suites) are avoided.
  # nixpkgs.buildPlatform = "x86_64-linux";

  # This option defines the first version of NixBSD installed on this
  # particular machine, and is used to maintain compatibility with
  # application data (e.g. databases) created on older versions.
  # Most users should NEVER change this value after the initial install.
  system.stateVersion = "@stateVersion@";
}
EOF
}

# --- Main ---

if [ "$showHardwareConfig" -eq 1 ]; then
  generate_hardware_config
  exit 0
fi

# Determine output directory
if [ "$outDir" = "/etc/nixos" ] && [ -n "$rootDir" ]; then
  outDir="${rootDir}${outDir}"
fi

# Create output directory
mkdir -p "$outDir"

# Write hardware-configuration.nix (always overwritten)
hwFile="${outDir}/hardware-configuration.nix"
echo "writing ${hwFile}..." >&2
generate_hardware_config > "$hwFile"

# Write configuration.nix (only if it doesn't exist or --force)
confFile="${outDir}/configuration.nix"
if [ "$force" -eq 1 ] || [ ! -e "$confFile" ]; then
  echo "writing ${confFile}..." >&2
  generate_configuration > "$confFile"
else
  echo "warning: not overwriting existing ${confFile}" >&2
fi

echo "Done. Edit ${confFile} to customize your system configuration." >&2
