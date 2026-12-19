# This module generates nixos-install, nixos-rebuild,
# nixos-generate-config, etc.

{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let
  tools = pkgs.callPackages ./package.nix {
    nix = config.nix.package.out;
    nixosVersion = config.system.nixos.version;
    nixosRevision = config.system.nixos.revision;
    configurationRevision = config.system.configurationRevision;
  };
in
{

  options.system.disableInstallerTools = mkOption {
    internal = true;
    type = types.bool;
    default = false;
    description = ''
      Disable nixos-rebuild, nixos-generate-config, nixos-installer
      and other NixOS tools. This is useful to shrink embedded,
      read-only systems which are not expected to be rebuild or
      reconfigure themselves. Use at your own risk!
    '';
  };

  options.installer.prebuiltSystem = mkOption {
    type = types.nullOr types.str;
    default = null;
    example = "/nix/store/...-nixos-system-nixbsd-base-x86_64-unknown-freebsd";
    description = ''
      Store path of a prebuilt system toplevel that `nixbsd-install-to-disk`
      installs by default instead of building the generated configuration.
      The path is not part of this system's closure: it is fetched from the
      configured substituters at install time, so it must be in a binary
      cache. The installed system must mount `/dev/gpt/nixos` as `/` and
      `/dev/msdosfs/ESP` as `/boot`, the layout the installer creates.
    '';
  };

  config = lib.mkMerge [
    (lib.mkIf (config.installer.prebuiltSystem != null) {
      environment.etc."nixbsd/prebuilt-system".text = config.installer.prebuiltSystem + "\n";
    })

    (lib.mkIf (config.nix.enable && !config.system.disableInstallerTools) {
      environment.systemPackages = with tools; [
        nixos-install
        nixos-rebuild
        nixos-version
        nixos-enter
        nixos-generate-config
        nixbsd-install-to-disk
      ];
    })

    # These may be used in auxiliary scripts (ie not part of toplevel), so they are defined unconditionally.
    ({
      system.build = { inherit (tools) nixos-install nixos-rebuild nixos-enter nixos-generate-config nixbsd-install-to-disk; };
      system.installerDependencies = [ pkgs.installShellFiles ];
    })
  ];

}
