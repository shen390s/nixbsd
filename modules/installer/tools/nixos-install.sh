#! @runtimeShell@
# shellcheck shell=bash

set -e
shopt -s nullglob

export PATH=@path@:$PATH

# Ensure a consistent umask.
umask 0022

# Parse the command line for the -I flag
extraBuildFlags=()
flakeFlags=()

mountPoint=/mnt
channelPath=
system=
verbosity=()

cleanups=()
trap 'set +e; for cleanup in "${cleanups[@]}"; do $cleanup 2>/dev/null; done' EXIT

while [ "$#" -gt 0 ]; do
    i="$1"; shift 1
    case "$i" in
        --max-jobs|-j|--cores|-I|--substituters)
            j="$1"; shift 1
            extraBuildFlags+=("$i" "$j")
            ;;
        --option|--arg|--argstr)
            j="$1"; shift 1
            k="$1"; shift 1
            extraBuildFlags+=("$i" "$j" "$k")
            ;;
        --root)
            mountPoint="$1"; shift 1
            ;;
        --system|--closure)
            system="$1"; shift 1
            ;;
        --flake)
          flake="$1"
          flakeFlags=(--experimental-features 'nix-command flakes')
          shift 1
          ;;
        --recreate-lock-file|--no-update-lock-file|--no-write-lock-file|--no-registries|--commit-lock-file)
          lockFlags+=("$i")
          ;;
        --update-input)
          j="$1"; shift 1
          lockFlags+=("$i" "$j")
          ;;
        --override-input)
          j="$1"; shift 1
          k="$1"; shift 1
          lockFlags+=("$i" "$j" "$k")
          ;;
        --channel)
            channelPath="$1"; shift 1
            ;;
        --no-channel-copy)
            noChannelCopy=1
            ;;
        --no-root-password|--no-root-passwd)
            noRootPasswd=1
            ;;
        --no-bootloader)
            noBootLoader=1
            ;;
        --show-trace|--impure|--keep-going)
            extraBuildFlags+=("$i")
            ;;
        --help)
            exec man nixos-install
            exit 1
            ;;
        --debug)
            set -x
            ;;
        -v*|--verbose)
            verbosity+=("$i")
            ;;
        *)
            echo "$0: unknown option \`$i'"
            exit 1
            ;;
    esac
done

if ! test -e "$mountPoint"; then
    echo "mount point $mountPoint doesn't exist"
    exit 1
fi

# Verify permissions are okay-enough
checkPath="$(realpath "$mountPoint")"
while [[ "$checkPath" != "/" ]]; do
    mode="$(ls -ld "$checkPath" | awk '{print $1}')"
    # Check that "others" have at least read+execute (r-x)
    other_r="${mode:7:1}"
    other_x="${mode:9:1}"
    if [[ "$other_r" == "-" || "$other_x" == "-" ]]; then
        echo "path $checkPath should have permissions that allow others to read and traverse it. Consider running 'chmod o+rx $checkPath'."
        exit 1
    fi
    checkPath="$(dirname "$checkPath")"
done

# Get the path of the NixOS configuration file.
if [[ -z $NIXOS_CONFIG ]]; then
    NIXOS_CONFIG=$mountPoint/etc/nixos/configuration.nix
fi

if [[ ${NIXOS_CONFIG:0:1} != / ]]; then
    echo "$0: \$NIXOS_CONFIG is not an absolute path"
    exit 1
fi

# Make <nixbsd> and <nixpkgs> resolvable when neither NIX_PATH nor -I
# provides them (e.g. under sudo), from the sources the live system records
# in /run/current-system/sources. nixos-rebuild uses the same lookup.
findSearchPath() {
    local name="$1" i
    local iflags=()
    for ((i = 0; i < ${#extraBuildFlags[@]}; i++)); do
        if [[ ${extraBuildFlags[i]} == -I ]]; then
            iflags+=(-I "${extraBuildFlags[i + 1]}")
            i=$((i + 1))
        fi
    done
    nix-instantiate --find-file "$name" "${iflags[@]}" 2>/dev/null
}
if [[ -z $flake ]]; then
    for name in nixbsd nixpkgs; do
        findSearchPath "$name" >/dev/null && continue
        for src in "/run/current-system/sources/$name" "/nix/var/nix/profiles/nixbsd-sources/$name"; do
            if [[ -e $src ]]; then
                extraBuildFlags+=(-I "$name=$(readlink -f "$src")")
                break
            fi
        done
    done
fi

if [[ -n $flake ]]; then
    if [[ $flake =~ ^(.*)\#([^\#\"]*)$ ]]; then
       flake="${BASH_REMATCH[1]}"
       flakeAttr="${BASH_REMATCH[2]}"
    fi
    if [[ -z "$flakeAttr" ]]; then
        echo "Please specify the name of the NixOS configuration to be installed, as a URI fragment in the flake-uri."
        echo "For example, to use the output nixosConfigurations.foo from the flake.nix, append \"#foo\" to the flake-uri."
        exit 1
    fi
    flakeAttr="nixosConfigurations.\"$flakeAttr\""
fi

# Resolve the flake.
if [[ -n $flake ]]; then
    flake=$(nix "${flakeFlags[@]}" flake metadata --json "${extraBuildFlags[@]}" "${lockFlags[@]}" -- "$flake" | jq -r .url)
fi

if [[ ! -e $NIXOS_CONFIG && -z $system && -z $flake ]]; then
    echo "configuration file $NIXOS_CONFIG doesn't exist"
    exit 1
fi

# A place to drop temporary stuff.
tmpdir="$(mktemp -d -p "$mountPoint")"
cleanups+=("rm -rf $tmpdir")

# store temporary files on target filesystem by default
export TMPDIR=${TMPDIR:-$tmpdir}

sub="auto?trusted=1"

# Copy the NixOS/Nixpkgs sources to the target as the initial contents
# of the NixOS channel.
if [[ -z $noChannelCopy ]]; then
    if [[ -z $channelPath ]]; then
        channelPath="$(nix-env -p /nix/var/nix/profiles/per-user/root/channels -q nixos --no-name --out-path 2>/dev/null || echo -n "")"
    fi
    if [[ -n $channelPath ]]; then
        echo "copying channel..."
        mkdir -p "$mountPoint"/nix/var/nix/profiles/per-user/root
        nix-env --store "$mountPoint" "${extraBuildFlags[@]}" --extra-substituters "$sub" \
                -p "$mountPoint"/nix/var/nix/profiles/per-user/root/channels --set "$channelPath" --quiet \
                "${verbosity[@]}"
        install -m 0700 -d "$mountPoint"/root/.nix-defexpr
        ln -sfn /nix/var/nix/profiles/per-user/root/channels "$mountPoint"/root/.nix-defexpr/channels
    fi
fi

# Mark the target as a NixOS installation, otherwise switch-to-configuration will chicken out.
mkdir -m 0755 -p "$mountPoint/etc" "$mountPoint/run"
touch "$mountPoint/etc/NIXOS"

# Create a bind mount for each of the mount points inside the target file
# system. This preserves the validity of their absolute paths after changing
# the root with `nixos-enter`.
# Without this the bootloader installation may fail due to options that
# contain paths referenced during evaluation, like initrd.secrets.
# when not root, re-execute the script in an unshared namespace
# On Linux this is done recursively, but that doesn't seem to be an option
# on FreeBSD, so let's hope this works
case "@hostPlatform@" in
    *-freebsd)
        # Create a symlink so that paths like /mnt/mnt/... resolve correctly
        # when nixos-enter uses chroot. A nullfs mount of $mountPoint onto
        # $mountPoint$mountPoint causes "Resource deadlock avoided" because
        # the target is inside the source.  A symlink avoids that issue.
        if [[ "$mountPoint" != "/" ]]; then
            ln -sfn "/" "$mountPoint$mountPoint" 2>/dev/null || true
            cleanups+=("rm -f '$mountPoint$mountPoint'")
        fi
        ;;
    *-openbsd)
        mkdir -p "$mountPoint/dev"
        (cd "$mountPoint/dev" && "@makedev@" all)
        ln -sfn "/" "$mountPoint$mountPoint" 2>/dev/null || true
        cp -rL /etc/ssl "$mountPoint/etc/ssl"
        cp -rL /etc/nix "$mountPoint/etc/nix"
        cleanups+=("rm '$mountPoint'")
        ;;
esac

# Build the system configuration in the target filesystem.
if [[ -z $system ]]; then
    socat_pid=
    case "@hostPlatform@" in
        *-freebsd)
            storeFlags=("--store" "$mountPoint" "--extra-substituters" "$sub")
            chrootFlags=()
            nixPrefix=""
            ;;
        *)
            # if we don't have a sandbox we need to do shenannigans to be able to build in the chroot
            storeFlags=("--extra-substituters" "unix:///socat-socket?trusted=1")
            chrootFlags=("nixos-enter" "--no-system" "--root" "$mountPoint" "--")
            extraBuildFlags+=("--allow-symlinked-store")
            outLink="$tmpdir/nix"
            if [[ -z "$flake" ]]; then
                nix-build --out-link "$outLink" "${extraBuildFlags[@]}" \
                    '<nixbsd/nixos>' -A config.nix.package -I "nixos-config=$NIXOS_CONFIG" "${verbosity[@]}"
                nixPath="$(readlink -f "$outLink")"
            else
                nix "${flakeFlags[@]}" build "$flake#$flakeAttr.config.nix.package" "${verbosity[@]}" \
                    "${extraBuildFlags[@]}" "${lockFlags[@]}" --out-link "$outLink"
                nixPath="$(readlink -f "$outLink")"
                nix "${flakeFlags[@]}" build "$flake#$flakeAttr.pkgs.gitMinimal" "${verbosity[@]}" \
                    "${extraBuildFlags[@]}" "${lockFlags[@]}" --out-link "$outLink"
                gitPath="$(readlink -f "$outLink")"
            fi
            if [[ -n "$flake" && "$flake" == "path:$mountPoint/"* ]]; then
                flake="${flake/path:${mountPoint}/path:}"
            fi
            nix --experimental-features nix-command copy --no-check-sigs \
                --to "$mountPoint" "$nixPath"
            nix --experimental-features nix-command copy --no-check-sigs \
                --to "$mountPoint" "$gitPath"
            socat "UNIX-LISTEN:$mountPoint/socat-socket,fork,reuseaddr" "UNIX-CONNECT:/nix/var/nix/daemon-socket/socket" & sleep 0.5
            socat_pid=$!
            cleanups+=("kill -INT $socat_pid")
            nixPrefix="$nixPath/bin/"
            PATH="$gitPath/bin:$PATH"
            ;;
    esac

    # Use the remote builders the target configuration declares
    # (nix.buildMachines). The live system's nix.conf does not know about
    # them, so without this a configuration that cross-compiles on a Linux
    # builder (nixpkgs.buildPlatform) fails with "platform mismatch".
    # Skipped when builders are given on the command line.
    if [[ " ${extraBuildFlags[*]} " != *" builders "* ]]; then
        # Evaluate against the same store as the build below: on FreeBSD the
        # live store cannot hold the paths evaluation creates, the target can.
        # The chroot store flags only make sense inside the chroot.
        evalStoreFlags=()
        [[ ${#chrootFlags[@]} -ne 0 ]] || evalStoreFlags=("${storeFlags[@]}")
        # One evaluation, with a default for configurations without
        # builders, so that any error here is a real one and is shown
        # instead of silently installing without the builders.
        builderExpr='c: builtins.toJSON {
            machines = c.environment.etc."nix/machines".text or "";
            useSubst = c.nix.settings.builders-use-substitutes or false;
        }'
        builderErr="$tmpdir/builders.err"
        if [[ -z $flake ]]; then
            builderInfo="$(nix-instantiate --eval --strict --json "${evalStoreFlags[@]}" "${extraBuildFlags[@]}" \
                -I "nixos-config=$NIXOS_CONFIG" \
                --expr "($builderExpr) (import <nixbsd/nixos> {}).config" 2>"$builderErr" | jq -r .)" || builderInfo=""
        else
            builderInfo="$(nix "${flakeFlags[@]}" eval --raw "${evalStoreFlags[@]}" "${lockFlags[@]}" \
                "$flake#$flakeAttr.config" --apply "$builderExpr" 2>"$builderErr")" || builderInfo=""
        fi
        if [[ -z "$builderInfo" ]]; then
            echo "warning: could not read remote builders (nix.buildMachines) from the configuration:" >&2
            sed 's/^/  /' "$builderErr" >&2
            echo "  Installing without them; a configuration that cross-compiles will fail." >&2
        fi
        machines="$(printf '%s' "$builderInfo" | jq -r '.machines // ""' 2>/dev/null || true)"
        useSubst="$(printf '%s' "$builderInfo" | jq -r '.useSubst // false' 2>/dev/null || true)"
        if [[ -n "${machines//[[:space:]]/}" ]]; then
            machinesFile="$tmpdir/machines"
            printf '%s\n' "$machines" > "$machinesFile"
            echo "using remote builders from the configuration:"
            sed 's/^/  /' "$machinesFile"
            # Check every builder before building. When nix cannot reach a
            # builder it silently drops it and then reports every derivation
            # for that platform as "platform mismatch", hiding the real cause.
            # Fields: URI systems ssh-key ...; the key must exist here, in the
            # live system, since this process makes the SSH connections.
            # Set NIXOS_INSTALL_SKIP_BUILDER_CHECK=1 to skip.
            if [[ -z "${NIXOS_INSTALL_SKIP_BUILDER_CHECK:-}" ]]; then
                builderErrors=0
                while read -r uri _systems key _rest; do
                    [[ -n "$uri" && "$uri" != \#* ]] || continue
                    storeUri="$uri"
                    if [[ -n "$key" && "$key" != - ]]; then
                        if [[ ! -r "$key" ]]; then
                            echo "error: SSH key $key for builder $uri is missing on this system." >&2
                            echo "       Copy it there (readable by root) before installing." >&2
                            builderErrors=$((builderErrors + 1))
                            continue
                        fi
                        [[ "$storeUri" == *\?* ]] && storeUri="$storeUri&ssh-key=$key" || storeUri="$storeUri?ssh-key=$key"
                    fi
                    echo "checking builder $uri..."
                    # BatchMode: fail instead of prompting for a password or an
                    # unknown host key, as the build itself would.
                    if ! out="$(NIX_SSHOPTS="${NIX_SSHOPTS:-} -o BatchMode=yes -o ConnectTimeout=15" \
                            nix --extra-experimental-features nix-command store info \
                            --store "$storeUri" 2>&1)"; then
                        echo "error: cannot reach builder $uri:" >&2
                        printf '%s\n' "$out" | sed 's/^/  /' >&2
                        echo "       Check the key, and accept the host key once as root:" >&2
                        echo "         ssh${key:+ -i $key} ${uri#*://} true" >&2
                        builderErrors=$((builderErrors + 1))
                    fi
                done < "$machinesFile"
                if [[ $builderErrors -gt 0 ]]; then
                    echo "error: $builderErrors remote builder(s) unusable; not installing." >&2
                    echo "       (Set NIXOS_INSTALL_SKIP_BUILDER_CHECK=1 to try anyway.)" >&2
                    exit 1
                fi
            fi
            # Inside the chroot (non-FreeBSD hosts) the file is seen without
            # the mount point prefix.
            builderFile="$machinesFile"
            [[ ${#chrootFlags[@]} -eq 0 ]] || builderFile="${machinesFile#"$mountPoint"}"
            extraBuildFlags+=(--option builders "@$builderFile")
            [[ "$useSubst" == false ]] || extraBuildFlags+=(--option builders-use-substitutes true)
        elif [[ -n "$builderInfo" ]]; then
            echo "no remote builders configured; building on this machine."
        fi
    else
        echo "using remote builders given on the command line."
    fi

    outLink="$tmpdir/system"
    if [[ -z $flake ]]; then
        echo "building the configuration in $NIXOS_CONFIG..."
        "${chrootFlags[@]}" "${nixPrefix}nix-build" --out-link "$outLink" \
            "${storeFlags[@]}" "${extraBuildFlags[@]}" \
            '<nixbsd/nixos>' -A system -I "nixos-config=$NIXOS_CONFIG" "${verbosity[@]}"
    else
        echo "building the flake in $flake..."
        "${chrootFlags[@]}" "${nixPrefix}nix" "${flakeFlags[@]}" build \
            "$flake#$flakeAttr.config.system.build.toplevel" \
            "${storeFlags[@]}" "${verbosity[@]}" \
            "${extraBuildFlags[@]}" "${lockFlags[@]}" --out-link "$outLink"
    fi
    system=$(readlink -f "$outLink")
fi

# Set the system profile to point to the configuration. TODO: combine
# this with the previous step once we have a nix-env replacement with
# a progress bar.
nix-env --store "$mountPoint" "${extraBuildFlags[@]}" \
        --extra-substituters "$sub" \
        -p "$mountPoint"/nix/var/nix/profiles/system --set "$system" "${verbosity[@]}"

# nixos-rebuild on the installed machine evaluates <nixbsd/nixos> and needs
# the NixBSD and nixpkgs sources. Systems built with nixbsd.nixPath (the
# default) carry the sources they were built from in $system/sources.
# For a system without them (an older prebuilt --system path, or
# nixbsd.nixPath.enable = false), store the live system's sources in the
# target as profiles, which nixos-rebuild falls back to.
# ($system may exist only in the target store, so look there, and test the
# link itself: its target is an absolute store path.)
hasSource() { [[ -L $mountPoint$system/sources/$1 ]]; }
if ! hasSource nixbsd || ! hasSource nixpkgs; then
    for name in nixbsd nixpkgs; do
        if src=$(findSearchPath "$name") && [[ -n $src ]]; then
            src=$(readlink -f "$src")
            echo "recording the $name sources ($src) for nixos-rebuild..."
            mkdir -p "$mountPoint"/nix/var/nix/profiles/nixbsd-sources
            nix-env --store "$mountPoint" "${extraBuildFlags[@]}" --extra-substituters "$sub" \
                    -p "$mountPoint/nix/var/nix/profiles/nixbsd-sources/$name" --set "$src" \
                    --quiet "${verbosity[@]}"
        else
            echo "warning: <$name> not found; nixos-rebuild on the installed system will need -I $name=..." >&2
        fi
    done
fi

# Clean up temporary files copied for the build (OpenBSD only).
case "@hostPlatform@" in
    *-openbsd)
        rm -rf "$mountPoint/etc/ssl" "$mountPoint/etc/nix"
        ;;
esac

# Switch to the new system configuration.  This will install Grub with
# a menu default pointing at the kernel/initrd/etc of the new
# configuration.
if [[ -z $noBootLoader ]]; then
    echo "installing the boot loader..."
    export mountPoint
    NIXOS_INSTALL_BOOTLOADER=1 nixos-enter --root "$mountPoint" -c "$(cat <<'EOF'
      /run/current-system/bin/switch-to-configuration boot
EOF
)"
fi

# Ask the user to set a root password, but only if the passwd command
# exists (i.e. when mutable user accounts are enabled).
if [[ -z $noRootPasswd ]] && [ -t 0 ]; then
    if nixos-enter --root "$mountPoint" -c 'test -e /nix/var/nix/profiles/system/sw/bin/passwd'; then
        set +e
        nixos-enter --root "$mountPoint" -c 'echo "setting root password..." && /nix/var/nix/profiles/system/sw/bin/passwd'
        exit_code=$?
        set -e

        if [[ $exit_code != 0 ]]; then
            echo "Setting a root password failed with the above printed error."
            echo "You can set the root password manually by executing \`nixos-enter --root ${mountPoint@Q}\` and then running \`passwd\` in the shell of the new system."
            exit $exit_code
        fi
    fi
fi

echo "installation finished!"
