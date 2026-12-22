{
  lib,
  stdenv,
  replaceVarsWith,
  installShellFiles,
  runtimeShell,
  nix,
  jq,
  socat,
  freebsd,
  openbsd,
  coreutils,
  gnused,
  gnugrep,
  nixosVersion ? "0",
  nixosCodeName ? null,
  nixosRevision ? "nobody",
  configurationRevision ? "never",
}:
let
  makeProg =
    args:
    replaceVarsWith {
      inherit (args) name src;
      dir = "bin";
      isExecutable = true;
      nativeBuildInputs = [ installShellFiles ];
      postInstall = ''
        installManPage ${args.manPage}
      '';
      replacements = lib.removeAttrs args [
        "name"
        "src"
        "manPage"
      ];
    };
in
rec {

  nixos-install = makeProg {
    name = "nixos-install";
    src = ./nixos-install.sh;
    inherit runtimeShell;
    hostPlatform = stdenv.hostPlatform.system;
    path = lib.makeBinPath (
      [
        jq
        nixos-enter
        nix
      ]
      ++ lib.optionals stdenv.hostPlatform.isFreeBSD [
        freebsd.bin
        freebsd.mount
      ]
      ++ lib.optionals (!stdenv.hostPlatform.isFreeBSD && !stdenv.hostPlatform.isOpenBSD) [
        socat
      ]
      ++ lib.optionals stdenv.hostPlatform.isOpenBSD [
        openbsd.mknod
      ]
    );
    manPage = ./manpages/nixos-install.8;
    makedev = if stdenv.hostPlatform.isOpenBSD then lib.getExe openbsd.makedev else "MAKEDEV";
  };

  nixos-rebuild = makeProg {
    name = "nixos-rebuild";
    src = ./nixos-rebuild.sh;
    inherit runtimeShell nix;
    path = lib.makeBinPath (
      [
        coreutils
        gnused
        gnugrep
        jq
      ]
      ++ lib.optionals stdenv.hostPlatform.isFreeBSD [
        freebsd.bin
      ]
    );
    manPage = ./manpages/nixos-rebuild.8;
  };

  nixos-version = makeProg {
    name = "nixos-version";
    src = ./nixos-version.sh;
    inherit runtimeShell;
    version = nixosVersion;
    codeName = nixosCodeName;
    revision = nixosRevision;
    # Empty when unknown; the script reports that. Leaving the placeholder
    # unsubstituted fails the substitution check of the build.
    configurationRevision = if configurationRevision == null then "" else configurationRevision;
    json = builtins.toJSON (
      {
        inherit nixosVersion;
      }
      // lib.optionalAttrs (nixosRevision != null) {
        inherit nixosRevision;
      }
      // lib.optionalAttrs (configurationRevision != null) {
        inherit configurationRevision;
      }
    );
    manPage = ./manpages/nixos-version.8;
  };

  nixos-enter = makeProg {
    name = "nixos-enter";
    src = ./nixos-enter.sh;
    inherit runtimeShell;
    hostPlatform = stdenv.hostPlatform.system;
    manPage = ./manpages/nixos-enter.8;
  };

  nixos-generate-config = makeProg {
    name = "nixos-generate-config";
    src = ./nixos-generate-config.sh;
    inherit runtimeShell;
    path = lib.makeBinPath (
      [
        coreutils
        gnused
        gnugrep
      ]
      ++ lib.optionals stdenv.hostPlatform.isFreeBSD [
        freebsd.bin
        freebsd.mount
        freebsd.sysctl
        freebsd.kldstat
      ]
    );
    stateVersion = builtins.concatStringsSep "." (lib.take 2 (lib.splitVersion nixosVersion));
    manPage = ./manpages/nixos-generate-config.8;
  };

  nixbsd-install-to-disk = stdenv.mkDerivation {
    name = "nixbsd-install-to-disk";
    src = ./nixbsd-install-to-disk.sh;
    dontUnpack = true;
    installPhase = ''
      mkdir -p $out/bin
      cp $src $out/bin/nixbsd-install-to-disk
      chmod +x $out/bin/nixbsd-install-to-disk
    '';
  };
}
