# NixBSD
NixBSD is an attempt to make a reproducible and declarable BSD, based on [NixOS](https://nixos.org/).
Although theoretically much of this work could be copied to build other BSDs,
all work thus far has been focused on building a FreeBSD distribution.

### Scope
This repository targets the **FreeBSD base system on x86_64**: the kernel, world and boot loaders
(UEFI and BIOS), the init/rc system, core services (networking, sshd, users, the Nix daemon, jails,
netboot), and the ISO, installer and `nixos-rebuild`. These are what CI checks and the binary cache
serves.

Other nixpkgs packages are best effort. A package that does not build for FreeBSD is a nixpkgs
(or upstream) porting problem, and fixes belong there rather than in this repository.
The Xfce desktop and OpenBSD are kept as experimental configurations (see [Status](#status)).

## Structure
NixBSD has three main components

### Nix
Native FreeBSD Nix support is already upstream, and a fork is no longer necessary as of 2026.

### [Nixpkgs](https://github.com/rhelmot/nixpkgs/tree/freebsd-staging)
Most of the necessary Nixpkgs changes have already merged into upstream,
but a few changes are often needed during development of features.

### [NixBSD](https://github.com/nix-community/nixbsd)
This repository contains modules for building a system, like the `nixos` directory in nixpkgs.
When possible, modules are taken directly from nixpkgs without copying
(see references to `extPath` in [module-list](modules/module-list.nix).

Some modules are copied with modification from nixpkgs. The original files remain under the [MIT License](https://github.com/NixOS/nixpkgs/blob/master/COPYING) and copyright the original contributors.

Unfortunately, upstreaming NixBSD into NixOS would require a fair amount of reorganization and changes to init systems,
so is unlikely to happen anytime soon.

### freebsd-src
You may notice that there is no fork of [freebsd-src](https://cgit.freebsd.org/src/about/).
The changes required to FreeBSD code are minimal and concern mostly the build system,
so are included as [patches](https://github.com/rhelmot/nixpkgs/tree/freebsd-staging/pkgs/os-specific/bsd/freebsd/patches) in nixpkgs, or as calls to `sed` in package files.

## Building
The easiest way to test module changes is to build a virtual machine from Linux.

You can build sample configurations (directories in [configurations](configurations))
easily with the flake output `.#<configName>.<outputName>`
(the same as `.#packages.<buildSystem>.<configName>.<outputName>`), or by target platform with
`.#images.<platform>.<configName>.<outputName>`, e.g. `.#images.freebsd-x86_64.iso.isoImage`.
The `base` configuration provides a simple starting point with a user account and default services.

| Configuration | What it is |
| --- | --- |
| `base` | Minimal FreeBSD system with sshd, root and a `bestie` user |
| `extra` | `base` plus flakes and common tools |
| `iso` | Live/installer ISO (`isoImage`) |
| `freebsd-jails` | Host running an immich jail |
| `freebsd-netboot` | `extra` with the VM's Nix store and `/boot` mounted over the network |
| `linux` | `extra` with Linux binary compatibility (`boot.linux.enable`) |
| `modular-test` | Test configuration for modular services |
| `rshen-vm` | Example of a real machine's configuration, cross-built and installed with `nixos-install --system` |

Experimental configurations are in [configurations/experimental](configurations/experimental).
They are only reachable through `.#images` (or `.#experimentalConfigurations`), and `nix flake check`,
CI and `hydraJobs` leave them out:

| Configuration | What it is |
| --- | --- |
| `graphical` | Xfce desktop with LightDM, e.g. `.#images.freebsd-x86_64.graphical.toplevel` |
| `openbsd-base`, `openbsd-nginx` | OpenBSD targets, e.g. `.#images.openbsd-x86_64.openbsd-base.vm` |

All outputs from `system.build` are available, plus a few more. When developing you may want:

* `toplevel`: Top-level derivation, containing the kernel, etc, software, activation script, and more.
  You'll find it linked in the VM image at `/run/current-system` after activation.
* `vm`: A script that runs a virtual machine containing the `toplevel`, booted with UEFI. The system is booted from a writable CoW copy, so activation will run and you can edit files
* `closureInfo`: The closure-info of `toplevel.drvPath`.
* `vmClosureInfo`: the closure-info of `vm.drvPath`.

The `closureInfo` and `vmClosureInfo` outputs include metadata about the [build closure](https://zero-to-nix.com/concepts/closures), including a list of all packages. Keeping a copy of this around will prevent nix from garbage-collecting all of your builds.

### Substituter
The flake's `nixConfig` adds a binary cache, `https://attic.shenrs.eu/nixbsd`
(key `nixbsd:j34fk3lP+zyZ+9cg78U10fx5cenTTZvEDhixxTzMbXE=`). It holds cross-built
FreeBSD packages, the ISO and `base` closures, and the build-time closure CI needs for the manual,
so it can save you hours. Accept it with `--accept-flake-config`.

Installed systems and the ISO use the same cache through the
`nixbsd.extraSubstituters` / `nixbsd.extraTrustedPublicKeys` options
([modules/misc/substituter.nix](modules/misc/substituter.nix)), with the older
`attic.mildlyfunctional.gay` cache as a fallback; its certificate currently does not match its
hostname, so expect harmless SSL warnings from it.

Store paths only match the cache when built the same way: a system cross-compiled from
`x86_64-linux` hits it, a native build on FreeBSD does not.

Note, however, that trusted substituters can maliciously modify outputs, so only use a cache you trust.

### Tips
* Building `vmImageRunner` for a minimal configuration can take over 8 hours on a fast machine, so keeping around `vmClosureInfo` is highly recommended. Just `base.vmClosureInfo` takes over 30GiB though, so you may want to delete it if you're low on space.
* Some package checks may fail intermittently under heavy load. If that happens you may want to build with `--max-jobs 4` or lower so fewer packages are competing for the CPU at the same time.
* To see what is happening, you might want to use [nix-output-monitor](https://github.com/maralorn/nix-output-monitor). For flake commands you can replace `nix` with `nom` to use it.

## Installing
See the [installation guide](doc/manual/installation/installation.md) for details. In short:

* Build the live ISO with `nix build .#images.freebsd-x86_64.iso.isoImage`
  (`result` is the ISO file). It boots on both UEFI and legacy BIOS (e.g. SeaBIOS);
  `isoImage.biosBootable = false` makes it UEFI-only.
* In the live system (root password `nixbsd`), `nixbsd-install-to-disk /dev/<disk>` partitions the
  disk (GPT, ESP + UFS) and installs the prebuilt `base` system from the binary cache, so nothing is
  compiled. `--edit` or `--config FILE` installs your own `configuration.nix` instead.
* A configuration built *in* the live system is a native FreeBSD build: thousands of derivations,
  several GB of RAM and hours. To avoid that, cross-compile on Linux, either:
  * build your configuration on a Linux machine (see `configurations/rshen-vm`), push it to a cache,
    and run `nixos-install --root /mnt --system <path>`; or
  * set `nixpkgs.buildPlatform = "x86_64-linux"` and a Linux `nix.buildMachines` entry in
    `configuration.nix` (templates are in the file `nixos-generate-config` writes).
    `nixos-install` picks up the builders from the configuration and checks them before building;
    the builder's SSH key must exist in the live system at the configured `sshKey` path.

## Status
* FreeBSD (x86_64): the ISO, `base` and installed systems build and boot in QEMU (UEFI and
  SeaBIOS) and in Proxmox (UEFI).
* CI ([.github/workflows/ci.yml](.github/workflows/ci.yml)) runs `nix flake check`, builds the
  installer tools and the manual, and evaluates the ISO. On failure, the flake check error is
  shown as an annotation on the job.
* Experimental, not checked by CI:
  * `graphical` (Xfce with LightDM) cross-compiled in full in December 2026, but has not been
    booted and tested. Parole and AccountsService are left out on FreeBSD. Its package fixes are in
    [overlays/desktop.nix](overlays/desktop.nix), applied only to this configuration; most of them
    belong in nixpkgs.
  * OpenBSD: the system no longer evaluates (`expected a string but found null`), and nixpkgs'
    OpenBSD cross toolchain fails to build (`libunwind-static`: `undefined symbol: _DYNAMIC`).
* Local QEMU boot and install tests, and a script to push builds to an Attic cache, are in
  [tests/](tests/README.md) and [scripts/](scripts/).

## Contributing
We'd be happy to review any pull requests! If you have any problems please open an issue on this repo, we're using this issue tracker for nix and nixpkgs issues as well.

Contributions should be formatted with [nixfmt](https://github.com/serokell/nixfmt). While you can use `nix fmt`,
that will rebuild the universe. You may want to run `nix-shell -p nixfmt --run "nixfmt ."` instead.

## tldr
In your nixbsd checkout:
```shell
# Build the VM and all dependencies, make sure Nix doesn't delete them
# Will likely take several hours
nix build .#base.vmClosureInfo --out-link .gcroots/vm
# Build the VM (actual build happened last step, should only take a few seconds)
nix build .#base.vm
# Run a VM
result/bin/run-nixbsd-base-vm
# login as root:toor or bestie:toor
```

or to just build and try a VM to play with without a local checkout:
```shell
nix run 'github:nixos-bsd/nixbsd#extra.vm'
```
but see the above warning about substituter trust before accepting the requested substituter.
This will put VM state files in the current directory.
