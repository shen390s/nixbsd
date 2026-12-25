# Default NIX_PATH, so nixos-rebuild, nix-build '<nixbsd/nixos>' and
# nix-shell work on every installed system, not only on the sample
# configurations. nixos-rebuild evaluates <nixbsd/nixos>, which needs
# <nixbsd>, <nixpkgs> and <nixos-config>.
#
# The sources are referenced with their string context, so they are part of
# the system closure and exist in the store of an installed machine.
{
  config,
  lib,
  _nixbsdNixpkgsPath,
  ...
}@args:
let
  cfg = config.nixbsd.nixPath;

  # A special argument set by the flake (self.outPath) and by
  # nixos/default.nix; other evaluations (e.g. a jail's nested system) do not
  # pass it. Declaring it as an argument with a default would not help: the
  # module system looks up every declared argument.
  nixbsdSource = args.nixbsdSource or ../..;

  # A flake input is already a store path string with context; keep it.
  # A path value (non-flake evaluation, e.g. nixos-rebuild on the machine
  # itself) that already lies in the store is registered as such instead of
  # being copied into the store a second time. Anything else is copied.
  storeRef =
    p:
    if builtins.isPath p then
      let
        s = toString p;
      in
      # builtins.storePath is not allowed in pure evaluation (flakes), which
      # lacks builtins.currentSystem.
      if lib.isStorePath s && builtins ? currentSystem then builtins.storePath s else "${p}"
    else
      "${p}";
in
{
  options.nixbsd.nixPath = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Set NIX_PATH to the NixBSD and nixpkgs sources this system was built
        from, plus `nixos-config=/etc/nixos/configuration.nix`, so that
        `nixos-rebuild` works without `-I` flags. This keeps both sources
        in the system closure.
      '';
    };

    configuration = lib.mkOption {
      type = lib.types.str;
      default = "/etc/nixos/configuration.nix";
      description = "The `nixos-config` entry of NIX_PATH.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.sessionVariables.NIX_PATH = lib.mkDefault (
      lib.concatStringsSep ":" [
        "nixbsd=${storeRef nixbsdSource}"
        "nixpkgs=${storeRef _nixbsdNixpkgsPath}"
        "nixos-config=${cfg.configuration}"
      ]
    );

    # The same sources at fixed paths, /run/current-system/sources/{nixbsd,
    # nixpkgs}. nixos-install and nixos-rebuild fall back to these when
    # NIX_PATH does not provide <nixbsd> or <nixpkgs> (sudo, cron, non-login
    # ssh), and nixos-install checks that the system it installs has them.
    # (Not in /etc: the live ISO copies /etc entries, and that would copy
    # the whole nixpkgs tree.)
    system.systemBuilderCommands = ''
      mkdir -p $out/sources
      ln -s ${storeRef nixbsdSource} $out/sources/nixbsd
      ln -s ${storeRef _nixbsdNixpkgsPath} $out/sources/nixpkgs
    '';
  };
}
