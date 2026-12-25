# Installation {#ch-installation}

This chapter describes how to install NixBSD on a machine using the
bootable live ISO image.

## Building the ISO {#sec-building-iso}

Build the live ISO from the NixBSD flake:

```console
$ nix build .#images.freebsd-x86_64.iso.isoImage
```

`.#packages.x86_64-linux.iso.isoImage` builds the same image. The output
is the ISO file itself, so `./result` is a symlink to
`nixbsd-<release>.<rev>.iso`.

The ISO records the store path of the `base` system configuration, which
`nixbsd-install-to-disk` installs by default (see
[](#sec-quick-install)). That system is not stored on the ISO; it is
fetched from the binary cache during installation. If you build an ISO
from a modified tree, push the matching `base` system to your cache (see
[](#sec-binary-cache)).

### Binary Cache {#sec-binary-cache}

The ISO and installed systems use these substituters by default, in
order:

- `https://attic.shenrs.eu/nixbsd` (key
  `nixbsd:j34fk3lP+zyZ+9cg78U10fx5cenTTZvEDhixxTzMbXE=`)
- `https://attic.mildlyfunctional.gay/nixbsd` (fallback)
- `https://cache.nixos.org`

They are set by the `nixbsd.extraSubstituters` and
`nixbsd.extraTrustedPublicKeys` options in
`modules/misc/substituter.nix`. To use a different cache for one
command, pass it on the command line:

```console
# nixos-install --root /mnt \
    --option substituters https://my.cache/nixbsd \
    --option trusted-public-keys 'nixbsd:...'
```

To fill a cache with everything an install needs, build the ISO and the
`base` system and push both closures. With the attic client:

```console
$ nix build --no-link --print-out-paths .#images.freebsd-x86_64.iso.isoImage \
    | xargs nix-store -qR | attic push <server>:nixbsd --stdin
$ nix build --no-link --print-out-paths .#images.freebsd-x86_64.base.toplevel \
    | xargs nix-store -qR | attic push <server>:nixbsd --stdin
```

The `base` store path depends on the whole source tree, so push again
after every change you build an ISO from.

::: {.note}
Cross-built paths (built on Linux) have different store hashes from
native builds done inside NixBSD. A plain `nixos-install` in the live
environment evaluates a native build and will not find the cross-built
paths in the cache, so it builds the whole toolchain from source. The
prebuilt-system install avoids this.
:::

## Booting the ISO {#sec-booting-iso}

### Physical Hardware {#sec-boot-physical}

Write the ISO to a USB drive:

```console
$ dd if=result/iso/nixbsd-*.iso of=/dev/sdX bs=4M status=progress
```

Then boot from the USB drive via your system's UEFI boot menu.

### Virtual Machine (QEMU with OVMF) {#sec-qemu-testing}

The VM needs UEFI firmware (OVMF), at least 4 GB of RAM, a virtio disk
of 20 GB or more, and network access for the binary cache. The OVMF
firmware path varies by distribution:

- NixOS/Nix: `$(nix build nixpkgs#OVMF.fd --no-link --print-out-paths)/FV/`
- Debian/Ubuntu: `/usr/share/OVMF/`
- Fedora: `/usr/share/edk2/ovmf/`

Create a virtual disk and a writable copy of the OVMF UEFI variables.
Keep `ovmf_vars.fd` after the install: the installer writes the boot
entry into it.

```console
$ OVMF=$(nix build nixpkgs#OVMF.fd --no-link --print-out-paths)/FV
$ qemu-img create -f qcow2 nixbsd-disk.qcow2 24G
$ cp $OVMF/OVMF_VARS.fd ovmf_vars.fd && chmod u+w ovmf_vars.fd
```

Boot the ISO with the console on the terminal:

```console
$ qemu-system-x86_64 \
    -enable-kvm -cpu host \
    -m 6G -smp 4 \
    -nographic -serial mon:stdio \
    -drive if=pflash,format=raw,readonly=on,file=$OVMF/OVMF_CODE.fd \
    -drive if=pflash,format=raw,file=ovmf_vars.fd \
    -drive file=nixbsd-disk.qcow2,if=none,id=hd0,format=qcow2 \
    -device virtio-blk-pci,drive=hd0 \
    -cdrom result -boot d \
    -nic user,hostfwd=tcp::2222-:22
```

The disk appears as `/dev/vtbd0` in the guest and the network card as
`em0`. Remove `-enable-kvm -cpu host` if hardware virtualization is not
available (use `-cpu max` instead); the install then takes much longer.
Drop `-nographic` to get a graphical window instead of the serial
console. Press `Ctrl-a x` to quit QEMU from the serial console.

### Live Environment Credentials {#sec-live-credentials}

- Root: `root` / `nixbsd`
- User: `nixbsd` / `nixbsd`
- SSH: `ssh -p 2222 root@localhost` (when using QEMU user networking above)

## Installing to Disk {#sec-installing}

### Quick Install {#sec-quick-install}

Log in to the live environment as `root` and run:

```console
# nixbsd-install-to-disk /dev/vtbd0
```

Type `yes` at the prompt, or pass `--yes` to skip it. The script
destroys the partition table on the disk and then:

1. creates a GPT table with a 512 MB EFI partition (label `ESP`) and a
   UFS root partition (label `nixos`), formats and mounts them on `/mnt`;
2. runs `nixos-generate-config --root /mnt`;
3. fetches the prebuilt `base` system recorded in
   `/etc/nixbsd/prebuilt-system` from the binary cache, retrying up to
   three times;
4. runs `nixos-install --root /mnt --system <path>`, which sets the
   system profile and installs the boot loader.

Nothing is compiled, so with a filled cache the install takes a few
minutes. Options:

- `--build` builds the generated `/mnt/etc/nixos/configuration.nix`
  instead of installing the prebuilt system. This builds from source
  inside the guest (see the note in [](#sec-binary-cache)).
- `--system PATH` installs another prebuilt system store path. It must
  be in a configured binary cache and must mount `/dev/gpt/nixos` as `/`
  and `/dev/msdosfs/ESP` as `/boot`.
- `--no-install` stops after generating the configuration, so you can
  continue with [](#sec-edit-config) and [](#sec-run-installer).
- `--edit` opens the generated `configuration.nix` in `$EDITOR` (default
  `vi`) before installing. Without `--yes`, the script asks whether to
  edit it.
- `--config FILE` uses `FILE` as `configuration.nix` instead of the
  generated one.
- `--mount-point DIR` uses `DIR` instead of `/mnt`.

If `configuration.nix` ends up different from the generated file (after
`--edit` or `--config`), the script builds it with `nixos-install` instead
of installing the prebuilt system, since the prebuilt system does not
contain your changes. That is a native build, which needs several GB of
RAM and can take hours, unless the configuration cross-compiles on a
Linux builder (the `nixpkgs.buildPlatform` comment in the generated
file).

The prebuilt system is `configurations/base`: hostname `nixbsd-base`,
SSH enabled, root password `toor`, and a `bestie` user (password `toor`)
in `wheel`. Change the passwords after the first boot. The generated
`/etc/nixos/configuration.nix` is not used until you run
`nixos-rebuild switch`.

Then power off and boot from the disk as described in
[](#sec-reboot).

The rest of this section describes the manual steps.

### Partitioning {#sec-partitioning}

The following example creates a GPT partition table with an EFI System
Partition and a UFS root partition. Adjust device names as appropriate
(`/dev/vtbd0` for virtio, `/dev/ada0` for AHCI/ATA).

```console
# gpart create -s gpt vtbd0
# gpart add -t efi -s 512m -l ESP vtbd0
# gpart add -t freebsd-ufs -l nixos vtbd0
```

::: {.note}
The partition labels are significant. The boot configuration references
the root filesystem as `/dev/gpt/nixos` and the EFI partition as
`/dev/msdosfs/ESP`. Use these labels or adjust your configuration
accordingly.
:::

### Formatting {#sec-formatting}

```console
# newfs_msdos -F 32 -c 1 -L ESP /dev/vtbd0p1
# newfs -U -L nixos /dev/vtbd0p2
```

::: {.note}
The `-c 1` flag sets 1 sector per cluster for FAT32, which is needed
to satisfy the minimum cluster count requirement on smaller partitions.
If the EFI partition is 512 MB or larger, you can omit `-c 1`.
:::

### Mounting {#sec-mounting}

```console
# mount /dev/vtbd0p2 /mnt
# mkdir -p /mnt/boot
# mount -t msdosfs /dev/vtbd0p1 /mnt/boot
```

### Generating Configuration {#sec-generate-config}

Generate the initial NixBSD configuration files by inspecting the
mounted target system:

```console
# nixos-generate-config --root /mnt
```

This creates:

- `/mnt/etc/nixos/configuration.nix` — Main system configuration
- `/mnt/etc/nixos/hardware-configuration.nix` — Detected hardware and filesystems

### Editing Configuration {#sec-edit-config}

Edit the main configuration file:

```console
# vim /mnt/etc/nixos/configuration.nix
```

Key settings to review:

```nix
{ config, lib, pkgs, ... }:
{
  imports = [ ./hardware-configuration.nix ];

  # Boot loader (should already be set)
  boot.loader.stand-freebsd.enable = true;

  # Set your hostname
  networking.hostName = "nixbsd";

  # Enable SSH
  services.sshd.enable = true;

  # Set root password
  users.users.root.initialPassword = "changeme";

  # Define a user account
  users.users.alice = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    initialPassword = "changeme";
  };

  # Locale (C.UTF-8 is built into FreeBSD's C library)
  i18n.defaultLocale = "C.UTF-8";

  system.stateVersion = "26.11";
}
```

### Running the Installer {#sec-run-installer}

Install the system to the mounted target:

```console
# nixos-install --root /mnt
```

You will be prompted to set a root password at the end. Use
`--no-root-passwd` to skip the password prompt (useful if you set
`initialPassword` in your configuration).

::: {.note}
The installer downloads packages from the binary cache. Ensure the live
environment has internet access. If the NixBSD binary cache is
unreachable, the installer will build packages from source, which takes
significantly longer.
:::

If the configuration declares remote builders (`nix.buildMachines`),
`nixos-install` uses them for the installation too, and prints them
before building. This is required when the configuration cross-compiles
(`nixpkgs.buildPlatform = "x86_64-linux"`), since the live system cannot
build Linux derivations itself. The SSH key named in `sshKey` must exist
in the live environment at that path, readable by root; copy it there
and connect once with `ssh -i <key> <user>@<builder>` to accept the host
key. Builders given with `--option builders ...` on the command line take
precedence.

### Rebooting {#sec-reboot}

After installation completes, unmount and reboot:

```console
# umount /mnt/boot
# umount /mnt
# reboot
```

For QEMU, use `poweroff` instead of `reboot`, then start the VM again
without `-cdrom` and `-boot d`, with the same `ovmf_vars.fd`, and mark
the disk as the boot device:

```console
$ qemu-system-x86_64 \
    -enable-kvm -cpu host \
    -m 6G -smp 4 \
    -nographic -serial mon:stdio \
    -drive if=pflash,format=raw,readonly=on,file=$OVMF/OVMF_CODE.fd \
    -drive if=pflash,format=raw,file=ovmf_vars.fd \
    -drive file=nixbsd-disk.qcow2,if=none,id=hd0,format=qcow2 \
    -device virtio-blk-pci,drive=hd0,bootindex=1 \
    -nic user,hostfwd=tcp::2222-:22
```

The system boots to a `login:` prompt on the serial console. Log in as
`root` (password `toor` after a quick install), or over SSH with
`ssh -p 2222 root@localhost`.

### Post-Install: Serial Console {#sec-serial-console}

To use a serial console (e.g., for headless QEMU with `-nographic` or
`-serial` options), create `/boot/loader.conf` on the installed system:

```console
# echo 'console="comconsole"' > /boot/loader.conf
```

This directs the FreeBSD boot loader and kernel to use the serial port
as the primary console.

## ZFS Installation {#sec-zfs-install}

NixBSD also supports ZFS as the root filesystem:

```console
# gpart create -s gpt vtbd0
# gpart add -t efi -s 512m -l ESP vtbd0
# gpart add -t freebsd-zfs -l nixos vtbd0

# newfs_msdos -F 32 -c 1 -L ESP /dev/vtbd0p1

# zpool create -o mountpoint=none -O mountpoint=/ -O atime=off -R /mnt zroot /dev/vtbd0p2
# zfs create -o mountpoint=/nix zroot/nix
# zfs create -o mountpoint=/var zroot/var
# zfs create -o mountpoint=/home zroot/home

# mkdir -p /mnt/boot
# mount -t msdosfs /dev/vtbd0p1 /mnt/boot

# nixos-generate-config --root /mnt
# nixos-install --root /mnt
```

Adjust `/mnt/etc/nixos/hardware-configuration.nix` to use
`fsType = "zfs"` if it was not auto-detected.

## Troubleshooting {#sec-install-troubleshooting}

### Activation fails on first boot {#sec-trouble-activation}

If the system reports "NixBSD system activation FAILED" and drops to a
rescue shell, this is typically caused by a dirty filesystem from a
non-graceful shutdown. From the rescue shell, run:

```console
bash-5.3# fsck -y /
bash-5.3# /run/current-system/activate
```

If activation then succeeds, the issue was `fsck` returning a non-zero
exit code after fixing the filesystem.

### nixos-rebuild reports "file nixbsd was not found" {#sec-trouble-nix-path}

`nixos-rebuild` needs `<nixbsd>`, `<nixpkgs>` and `<nixos-config>`.
Systems built from a NixBSD revision that has `modules/misc/nix-path.nix`
(the `nixbsd.nixPath` options) keep the sources they were built from in
`/run/current-system/sources`, set `NIX_PATH` to them, and `nixos-rebuild`
and `nixos-install` fall back to them when `NIX_PATH` is not set (sudo, cron,
ssh with a command). If the installed system has no sources (an older
prebuilt system, or `nixbsd.nixPath.enable = false`), `nixos-install`
stores the live system's sources in `/nix/var/nix/profiles/nixbsd-sources`
instead. Systems installed before all this have neither, so fetch the
sources once and pass them with `-I`:

```console
# nixbsd=$(nix-prefetch-url --unpack --print-path \
    https://github.com/shen390s/nixbsd/archive/develop.tar.gz | tail -n 1)
# nixpkgs=$(nix-prefetch-url --unpack --print-path \
    https://releases.nixos.org/nixos/unstable-small/nixos-26.11pre1040699.7d4b60cc1654/nixexprs.tar.xz | tail -n 1)
# nixos-rebuild switch -I nixbsd=$nixbsd -I nixpkgs=$nixpkgs \
    -I nixos-config=/etc/nixos/configuration.nix
```

Use the nixpkgs URL from `flake.lock` (`nodes.nixpkgs.locked.url`) of the
NixBSD revision you fetch: only the pinned nixpkgs matches the binary cache.
After that rebuild, `NIX_PATH` is set (log in again) and plain
`nixos-rebuild switch` works.

### mount_msdosfs: Invalid argument {#sec-trouble-msdosfs}

The `msdosfs` kernel module may not be loaded. The live ISO loads it
automatically, but if needed:

```console
# kldload msdosfs
```

### newfs_msdos: too few clusters for FAT32 {#sec-trouble-fat32-clusters}

Use `-c 1` to set 1 sector per cluster:

```console
# newfs_msdos -F 32 -c 1 -L ESP /dev/vtbd0p1
```

### Boot fails after install {#sec-trouble-boot-fail}

Verify the EFI boot files are in place:

```console
# ls /boot/efi/boot/bootx64.efi
# ls /boot/boot/lua/stand_config.lua
```

If missing, re-run the boot loader installer:

```console
# NIXOS_INSTALL_BOOTLOADER=1 /run/current-system/bin/switch-to-configuration boot
```

### Installer builds the whole toolchain {#sec-trouble-full-build}

If `nixos-install` reports thousands of derivations to build (starting
with `bootstrap-tools`, `coreutils` and `clang`), it is building a native
configuration that is not in the binary cache. Use the quick install
without `--build`, and check that the cache holds the prebuilt system:

```console
# nix path-info --store https://attic.shenrs.eu/nixbsd $(cat /etc/nixbsd/prebuilt-system)
```

If it is missing, push it from the build machine (see
[](#sec-binary-cache)).

### nix crashes with "Segmentation fault" while fetching {#sec-trouble-nix-segfault}

nix in the live environment sometimes crashes while substituting many
paths in parallel. `nixbsd-install-to-disk` retries the fetch up to three
times, and each retry continues from the paths already downloaded. If you
run the steps by hand, rerun the failed command.

### SSL warnings for attic.mildlyfunctional.gay {#sec-trouble-old-cache}

Warnings such as `unable to download
'https://attic.mildlyfunctional.gay/nixbsd/nix-cache-info': SSL peer
certificate ... was not OK` come from the fallback cache, whose
certificate does not match its hostname. nix skips it and uses the
other caches, so the warnings are harmless. To silence them, set
`nixbsd.extraSubstituters` to your own cache only.

### Cannot find disk device {#sec-trouble-disk-device}

Device names depend on the controller type:

- Virtio: `/dev/vtbd0`
- AHCI/SATA: `/dev/ada0`
- NVMe: `/dev/nvd0` or `/dev/nda0`

Use `geom disk list` to see available disks.
