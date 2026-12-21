# Time zone configuration.
#
# FreeBSD's libc reads the local time zone from /etc/localtime, so this
# module points that file at the requested zone in tzdata. It mirrors the
# NixOS `time.timeZone` option so configurations can be shared.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.time;
  tzdir = "${pkgs.tzdata}/share/zoneinfo";
  nospace = str: lib.filter (c: c == " ") (lib.stringToCharacters str) == [ ];
  timezone = lib.types.nullOr (lib.types.addCheck lib.types.str nospace) // {
    description = "null or string without spaces";
  };
in
{
  options.time.timeZone = lib.mkOption {
    default = null;
    type = timezone;
    example = "America/New_York";
    description = ''
      The time zone used when displaying times and dates. See
      <https://en.wikipedia.org/wiki/List_of_tz_database_time_zones>
      for a list of possible values.

      If null, no /etc/localtime is installed and the system uses UTC.
    '';
  };

  config = lib.mkIf (cfg.timeZone != null) {
    environment.etc = {
      zoneinfo.source = tzdir;
      localtime = {
        source = "/etc/zoneinfo/${cfg.timeZone}";
        mode = "direct-symlink";
      };
    };

    # Programs that honour TZDIR (e.g. GNU date) look zones up here.
    environment.sessionVariables.TZDIR = "/etc/zoneinfo";
  };
}
