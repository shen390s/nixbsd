{
  inputs = {
    nixpkgs.url = "https://channels.nixos.org/nixos-unstable-small/nixexprs.tar.xz";
    flake-compat.url = "https://flakehub.com/f/edolstra/flake-compat/1.tar.gz";
  };

  nixConfig = {
    extra-substituters = [
      "https://attic.shenrs.eu/nixbsd"
    ];
    extra-trusted-public-keys = [
      "nixbsd:j34fk3lP+zyZ+9cg78U10fx5cenTTZvEDhixxTzMbXE="
    ];
  };

  outputs =
    {
      self,
      nixpkgs,
      ...
    }:
    let
      inherit (nixpkgs) lib;

      makePkgs = system: import nixpkgs { inherit system; };
      forAllSystems = lib.genAttrs lib.systems.flakeExposed;

      # Supported configurations are the FreeBSD base system and variants of
      # it. Experimental ones (the Xfce desktop, OpenBSD) live under
      # configurations/experimental: they are buildable through `images`
      # and `experimentalConfigurations`, but `nix flake check`, CI and
      # Hydra leave them out.
      configBase = ./configurations;
      experimentalBase = configBase + "/experimental";
      configDirs =
        base:
        lib.filterAttrs (name: type: type == "directory" && name != "experimental") (builtins.readDir base);
      allConfigurations = self.nixosConfigurations // self.experimentalConfigurations;
      makeSystem =
        name: module:
        self.lib.nixbsdSystem {
          modules = [
            module
            {
              networking.hostName = "nixbsd-${name}";
              system.configurationRevision = self.rev or self.dirtyRev or "dirty";
            }
          ];
        };

      makeImage =
        buildPlatform: conf:
        let
          extended = conf.extendModules {
            modules = [
              {
                config.nixpkgs.buildPlatform = buildPlatform;
              }
            ];
          };
        in
        extended.config.system.build
        // {
          # appease `nix flake show`
          type = "derivation";
          name = "system-build";

          closureInfo = extended.pkgs.closureInfo {
            rootPaths = [ extended.config.system.build.toplevel.drvPath ];
          };
          vmClosureInfo = extended.pkgs.closureInfo {
            rootPaths = [ extended.config.system.build.vm.drvPath ];
          };
          isoClosureInfo = lib.optionalAttrs (extended.config.system.build ? isoImage) (
            extended.pkgs.closureInfo {
              rootPaths = [ extended.config.system.build.isoImage.drvPath ];
            }
          );
          system = extended.config.system.build.toplevel;
          inherit (extended) pkgs config;
        };
      # The ISO installs the cross-built `base` system by default, so an
      # install can be served entirely from the binary cache. The path is
      # recorded without string context: it is not pulled into the ISO
      # closure and must be pushed to the cache separately.
      withPrebuiltSystem =
        buildPlatform: name:
        let
          conf = allConfigurations.${name};
          base = makeImage buildPlatform self.nixosConfigurations.base;
        in
        if name == "iso" && self.nixosConfigurations ? base then
          conf.extendModules {
            modules = [
              {
                installer.prebuiltSystem = builtins.unsafeDiscardStringContext base.toplevel.outPath;
              }
            ];
          }
        else
          conf;
    in
    {
      lib.nixbsdSystem =
        args:
        import ./lib/eval-config.nix (
          args
          // {
            inherit (nixpkgs) lib;
            nixpkgsPath = nixpkgs.outPath;
            specialArgs = {
              nixbsdSource = self.outPath;
            }
            // (args.specialArgs or { });
          }
          // lib.optionalAttrs (!args ? system) { system = null; }
        );

      nixosConfigurations = lib.mapAttrs (name: _: makeSystem name (configBase + "/${name}")) (
        configDirs configBase
      );

      # Not a standard flake output, so `nix flake check` does not evaluate it.
      experimentalConfigurations = lib.mapAttrs (
        name: _: makeSystem name (experimentalBase + "/${name}")
      ) (configDirs experimentalBase);

      # Structured image outputs keyed by target platform and configuration name.
      # Usage:
      #   nix build .#images.freebsd-x86_64.iso.isoImage
      #   nix build .#images.freebsd-x86_64.base.vm
      #   nix build .#images.openbsd-x86_64.openbsd-base.vm
      images =
        let
          # Detect the current system for build platform (the machine doing the build)
          currentSystem = builtins.currentSystem or "x86_64-linux";

          # Group configurations by their target platform
          targetPlatformOf =
            name: conf:
            let
              hostPlatform = conf.config.nixpkgs.hostPlatform.system or "x86_64-freebsd";
            in
            if lib.hasInfix "freebsd" hostPlatform then
              "freebsd-x86_64"
            else if lib.hasInfix "openbsd" hostPlatform then
              "openbsd-x86_64"
            else
              hostPlatform;

          buildImage = name: makeImage currentSystem (withPrebuiltSystem currentSystem name);

          # Build a map: { freebsd-x86_64 = { iso = ...; base = ...; }; openbsd-x86_64 = { ... }; }
          allImages = lib.foldlAttrs (
            acc: name: conf:
            let
              target = targetPlatformOf name conf;
              image = buildImage name;
            in
            acc
            // {
              ${target} = (acc.${target} or { }) // {
                ${name} = image;
              };
            }
          ) { } allConfigurations;
        in
        allImages;

      # Standard packages output (keyed by build platform, for Hydra/CI compatibility).
      # Supported configurations only; experimental ones are under `images`.
      # Note: the top-level key is the BUILD platform (the machine compiling),
      # not the target. E.g. packages.x86_64-linux.iso builds a FreeBSD ISO on Linux.
      packages = forAllSystems (
        system:
        lib.mapAttrs (name: _: makeImage system (withPrebuiltSystem system name)) self.nixosConfigurations
        // {
          # One package with all installer tools in bin/ (flake outputs
          # must be derivations); each tool stays reachable as tools.<name>.
          tools =
            let
              hostPkgs = nixpkgs.legacyPackages.${system};
              tools = lib.filterAttrs (_: lib.isDerivation) (
                hostPkgs.callPackages ./modules/installer/tools/package.nix { }
              );
            in
            hostPkgs.symlinkJoin {
              name = "nixbsd-installer-tools";
              paths = lib.attrValues tools;
              passthru = tools;
            };
        }
      );

      # nixfmt-tree needs GHC, which nixpkgs cannot bootstrap on every
      # flake-exposed system (e.g. armv6l-linux); nixpkgs 26.11 also dropped
      # x86_64-darwin.
      formatter = lib.genAttrs [
        "x86_64-linux"
        "aarch64-linux"
        "aarch64-darwin"
      ] (system: (makePkgs system).nixfmt-tree);

      hydraJobs = lib.mapAttrs (
        name: attrs:
        {
          inherit (attrs) vm;
        }
        // lib.optionalAttrs (attrs ? systemImage && attrs.systemImage != null) {
          inherit (attrs) systemImage;
        }
        // lib.optionalAttrs (attrs ? isoImage) {
          inherit (attrs) isoImage;
        }
      ) (lib.getAttrs (lib.attrNames self.nixosConfigurations) self.packages.x86_64-linux);
    };
}
