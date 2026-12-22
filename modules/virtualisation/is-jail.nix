# boot.isJail is read by platform-independent modules (activation,
# filesystems, nix-daemon, ...), so it is declared for every platform, not
# only in the FreeBSD jails module.
{ lib, ... }:
{
  options.boot.isJail = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      Whether this NixBSD machine is a jail running
      in another NixBSD system.
    '';
  };
}
