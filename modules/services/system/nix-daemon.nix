/*
  Declares what makes the nix-daemon work on systemd.

  See also
   - nixos/modules/config/nix.nix: the nix.conf
   - nixos/modules/config/nix-remote-build.nix: the nix.conf
*/
{
  config,
  lib,
  pkgs,
  ...
}:

with lib;

let

  cfg = config.nix;

  nixPackage = cfg.package.out;

  isNixAtLeast = versionAtLeast (getVersion nixPackage);

  makeNixBuildUser = nr: {
    name = "nixbld${toString nr}";
    value = {
      description = "Nix build user ${toString nr}";

      /*
        For consistency with the setgid(2), setuid(2), and setgroups(2)
        calls in `libstore/build.cc', don't add any supplementary group
        here except "nixbld".
      */
      uid = builtins.add config.ids.uids.nixbld nr;
      isSystemUser = true;
      group = "nixbld";
      extraGroups = [ "nixbld" ];
    };
  };

  nixbldUsers = listToAttrs (map makeNixBuildUser (range 1 cfg.nrBuildUsers));

in
{
  ###### interface

  options = {

    nix = {

      enable = mkOption {
        type = types.bool;
        default = true;
        description = ''
          Whether to enable Nix.
          Disabling Nix makes the system hard to modify and the Nix programs and configuration will not be made available by NixOS itself.
        '';
      };

      package = mkOption {
        type = types.package;
        default = pkgs.nix;
        defaultText = literalExpression "pkgs.nix";
        description = ''
          This option specifies the Nix package instance to use throughout the system.
        '';
      };

      # Environment variables for running Nix.
      envVars = mkOption {
        type = types.attrs;
        internal = true;
        default = { };
        description = "Environment variables used by Nix.";
      };

      nrBuildUsers = mkOption {
        type = types.int;
        description = ''
          Number of `nixbld` user accounts created to
          perform secure concurrent builds.  If you receive an error
          message saying that “all build users are currently in use”,
          you should increase this value.
        '';
      };
    };
  };

  ###### implementation

  config = mkIf cfg.enable (mkMerge [
    {
      environment.systemPackages = [
        nixPackage
        pkgs.nix-info
        pkgs.gitMinimal
      ]
      ++ optional (config.programs.bash.completion.enable) pkgs.nix-bash-completions;

      services.tempfiles.specs = [
        {
          root = "/nix/var/nix";
          extraFlags = [
            "-d"
            "-e"
            "-U"
          ];
          text = ".\n\tdaemon-socket type=dir uname=root gname=root mode=0755";
        }
      ];

      # Set up the environment variables for running Nix.
      environment.sessionVariables = cfg.envVars;

      # Legacy configuration conversion.
      nix.settings.sandbox-fallback = false;
      nix.settings.sandbox-paths = [ "/bin/sh=${lib.getExe pkgs.pkgsStatic.bash}" ];

      # Nix builds in a jail on FreeBSD only from 2.35. With an older Nix
      # every build fails with "sandboxing builds is not supported on this
      # platform" (sandbox-fallback is off), so do not enable the sandbox.
      nix.settings.sandbox = mkIf (
        pkgs.stdenv.hostPlatform.isFreeBSD && lib.versionOlder (lib.getVersion cfg.package) "2.35"
      ) (lib.mkDefault false);

    }
    (mkIf (!config.boot.isJail) {
      init.services.nix-daemon = {
        description = "nix daemon for a multi-user store";
        dependencies = [
          "FILESYSTEMS"
          "tempfiles"
        ];

        # ssh for remote builders (nix.buildMachines), as on NixOS: builds
        # of non-root users go through the daemon.
        path =
          with pkgs;
          [
            nixPackage
            config.programs.ssh.package
          ]
          ++ optionals cfg.distributedBuilds [ gzip ];
        environment = cfg.envVars // {
          CURL_CA_BUNDLE = "/etc/ssl/certs/ca-certificates.crt";
        };

        startType = "foreground";
        startCommand = [ "${nixPackage}/bin/nix-daemon" ];

        # nix-daemon runs under daemon(8), and the pidfile holds the
        # supervisor's PID. Interrupt nix-daemon itself (it shuts down cleanly
        # on SIGINT) and the supervisor exits with it. Interrupting the
        # supervisor instead made it exit without stopping nix-daemon, so
        # every restart (e.g. a switch that changes Nix) left the old daemon
        # running.
        preStop = ''
          pkill -INT -P "$(cat ''${pidfile:-/dev/null})" &>/dev/null || true
        '';

      };
      nix.nrBuildUsers = mkDefault (
        if cfg.settings.auto-allocate-uids or false then
          0
        else
          max 32 (if cfg.settings.max-jobs == "auto" then 0 else cfg.settings.max-jobs)
      );

      users.users = nixbldUsers;
    })
  ]);
}
