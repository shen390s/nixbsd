{ lib, config, ... }:
with lib;
let
  cfg = config.nixbsd;
in
{
  options = {
    nixbsd.enableExtraSubstituters = mkOption {
      default = true;
      type = types.bool;
      description = ''
        Enable extra substituters from the NixBSD developers
      '';
    };

    nixbsd.extraSubstituters = mkOption {
      type = types.listOf types.str;
      default = [
        "https://attic.shenrs.eu/nixbsd"
        "https://attic.mildlyfunctional.gay/nixbsd"
      ];
      description = ''
        Binary caches used when `nixbsd.enableExtraSubstituters` is set.
        Override from the command line with, for example,
        `nix build --option substituters https://my.cache/nixbsd` or
        `nixos-install --option substituters https://my.cache/nixbsd`.
      '';
    };

    nixbsd.extraTrustedPublicKeys = mkOption {
      type = types.listOf types.str;
      default = [
        "nixbsd:j34fk3lP+zyZ+9cg78U10fx5cenTTZvEDhixxTzMbXE="
        "nixbsd:gwcQlsUONBLrrGCOdEboIAeFq9eLaDqfhfXmHZs1mgc="
      ];
      description = ''
        Public keys for `nixbsd.extraSubstituters`. When overriding the
        cache on the command line, also pass `--option trusted-public-keys`.
      '';
    };
  };

  config = {
    nix.settings = mkIf cfg.enableExtraSubstituters {
      substituters = cfg.extraSubstituters;
      trusted-public-keys = cfg.extraTrustedPublicKeys;
    };
  };
}
