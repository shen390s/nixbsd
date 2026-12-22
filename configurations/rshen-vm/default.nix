# rshen's Proxmox VM (172.16.216.31), cross-built on Linux so it can be
# installed with `nixos-install --system` without building in the VM.
#
# configuration.nix and hardware-configuration.nix are copies of the files
# nixos-generate-config wrote to /mnt/etc/nixos on the VM.
#
# Build: nix build .#images.freebsd-x86_64.rshen-vm.toplevel
{ config, lib, nixbsdSource, _nixbsdNixpkgsPath, ... }:
{
  imports = [ ./configuration.nix ];

  # flake.nix sets networking.hostName = "nixbsd-<name>"; keep the
  # hostname chosen in configuration.nix.
  networking.hostName = lib.mkForce "nixbsd";

  # Let nixos-rebuild on the installed system find <nixbsd> and <nixpkgs>.
  environment.sessionVariables.NIX_PATH = "nixbsd=${nixbsdSource}:nixpkgs=${_nixbsdNixpkgsPath}";

  # The `vm` output (CI's hydraJobs) needs a disk image; without one the
  # VM's root is tmpfs, which the boot loader cannot use.
  virtualisation.vmVariant.virtualisation.diskImage = "./${config.system.name}.qcow2";
}
