# Package fixes for FreeBSD/cross-compilation issues
final: prev:
let
  inherit (prev) lib;
  # True when building on FreeBSD for FreeBSD (e.g. nixos-install in the live
  # ISO). Cross builds from Linux skip checks anyway, so overrides gated on
  # this leave cross-built store paths, and the binary cache, untouched.
  nativeFreeBSD = prev.stdenv.buildPlatform.isFreeBSD && prev.stdenv.hostPlatform.isFreeBSD;

  # Cross-compiling for FreeBSD from Linux: FreeBSD binaries cannot run on
  # the build machine (no emulator), so GObject introspection and gtk-doc,
  # which run freshly built target binaries, cannot be generated.
  crossNoEmulator =
    prev.stdenv.hostPlatform.isFreeBSD
    && !(prev.stdenv.buildPlatform.canExecute prev.stdenv.hostPlatform)
    && !(prev.stdenv.hostPlatform.emulatorAvailable prev.buildPackages);

  # Rebuild a package that forces introspection on (nixpkgs usually turns
  # it off itself when no emulator exists) without introspection and API
  # docs. `flags` are the package's own meson options for that.
  withoutIntrospection =
    flags: pkg:
    pkg.overrideAttrs (old: {
      nativeBuildInputs =
        builtins.filter (
          d:
          let
            n = lib.getName d;
          in
          !(lib.hasPrefix "gobject-introspection" n || n == "mesonEmulatorHook" || n == "gtk-doc")
        ) (old.nativeBuildInputs or [ ])
        # gobject-introspection brought in the build machine's glib, whose
        # glib-mkenums/glib-genmarshal these packages still need.
        ++ [ prev.buildPackages.glib ];
      mesonFlags =
        builtins.filter (
          f: !(lib.hasInfix "introspection" f || lib.hasInfix "gtk_doc" f || lib.hasInfix "gtk-doc" f)
        ) (old.mesonFlags or [ ])
        ++ flags;
      # Keep the devdoc output, now empty, so references to it still work.
      postInstall =
        (old.postInstall or "")
        + lib.optionalString (builtins.elem "devdoc" (old.outputs or [ ])) ''
          mkdir -p "$devdoc"
        '';
    });

  # Packages in the graphical (Xfce) closure that force introspection on.
  noIntrospectionPkgs = {
    libwnck = [
      "-Dintrospection=disabled"
      "-Dgtk_doc=false"
    ];
  };
in
lib.mapAttrs (
  name: flags: if crossNoEmulator then withoutIntrospection flags prev.${name} else prev.${name}
) noIntrospectionPkgs
// {
  # nixpkgs applies a FreeBSD ports patch (patch-_assert) to lerc on
  # FreeBSD, but lerc 4.1.1 already contains the change, so patch fails
  # with "Reversed (or previously applied) patch detected". Drop it.
  lerc =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.lerc.overrideAttrs {
        patches = [ ];
        prePatch = "";
      }
    else
      prev.lerc;

  # ristretto's postInstall only builds an extra gdk-pixbuf loader cache
  # (HEIF/JXL/WebP), which runs gdk-pixbuf-query-loaders from the target.
  # Skip it when that cannot run; ristretto keeps the standard loaders.
  ristretto =
    if crossNoEmulator then prev.ristretto.overrideAttrs { postInstall = ""; } else prev.ristretto;

  # xfce4-settings only reads xapp's org.x.apps.portal GSettings schema at
  # runtime, and only if present. xapp pulls in pygobject, which needs a
  # gobject-introspection that cannot be cross-built without an emulator.
  # colord (via argyllcms) cannot be cross-built either; it is optional.
  xfce4-settings =
    if crossNoEmulator then
      (prev.xfce4-settings.override { withColord = false; }).overrideAttrs (old: {
        buildInputs = builtins.filter (d: lib.getName d != "xapp") (old.buildInputs or [ ]);
      })
    else
      prev.xfce4-settings;

  # Many packages add mesonEmulatorHook whenever they cross-compile, even
  # when they do not need to run target binaries (introspection already off).
  # Without an emulator for FreeBSD the hook fails to evaluate, so make it a
  # no-op there; meson then just does not run target binaries. The hook is
  # taken from the build package set, so check its *target* platform.
  mesonEmulatorHook =
    if
      prev.stdenv.targetPlatform.isFreeBSD
      && !(prev.stdenv.hostPlatform.canExecute prev.stdenv.targetPlatform)
      && !(prev.stdenv.targetPlatform.emulatorAvailable prev)
    then
      prev.makeSetupHook { name = "mesonEmulatorHook"; } (prev.writeText "no-emulator-hook.sh" "")
    else
      prev.mesonEmulatorHook;

  # SQLite's doCheck runs the "devtest" target which executes tests via Tcl.
  # These tests fail on FreeBSD (test infrastructure issues) and also when
  # cross-compiling (can't run target binaries on build host).
  sqlite = prev.sqlite.overrideAttrs (old: {
    doCheck = false;
  });

  # nixpkgs enables ibus on every non-Darwin Unix but dbus only on Linux,
  # and SDL3 asserts ibus -> dbus, so on FreeBSD it fails to evaluate
  # (pulled in by e.g. immich -> jellyfin-ffmpeg -> sdl2-compat).
  # (`prev.sdl3.override` cannot be used: reaching `.override` already
  # evaluates the failing assertion, so call the package file directly.)
  sdl3 =
    if prev.stdenv.hostPlatform.isFreeBSD then
      final.callPackage (prev.path + "/pkgs/by-name/sd/sdl3/package.nix") { ibusSupport = false; }
    else
      prev.sdl3;

  openbsd = prev.openbsd.overrideScope (
    ofinal: oprev: {
      # nixpkgs' stand lists ./cmd-buff-size.patch, but the file sits one
      # directory up (pkgs/cmd-buff-size.patch). Use it from there.
      stand = oprev.stand.overrideAttrs (old: {
        patches = map (
          p:
          if builtins.pathExists p then
            p
          else
            let
              up = dirOf (dirOf p) + "/${baseNameOf p}";
            in
            if builtins.pathExists up then up else p
        ) (old.patches or [ ]);
      });

      # /sbin/init, used as the OpenBSD init of NixBSD systems; nixpkgs has
      # no package for it.
      init = ofinal.mkDerivation {
        path = "sbin/init";
      };
    }
  );

  # tzdata's "now.ck" check fails once the build date is past a recorded
  # transition ("zones America/Phoenix and America/Vancouver identical from
  # now on"). Cross builds never run checks, so only disable them for native
  # FreeBSD builds; this keeps cross-built store paths (and the binary
  # cache) unchanged.
  tzdata = if nativeFreeBSD then prev.tzdata.overrideAttrs { doCheck = false; } else prev.tzdata;

  # chardet's test suite has a test with a 60s pytest-timeout that fails
  # under build load (test_encoding_detection_all). It is only needed on the
  # build platform for the Nix manual (via json-schema-for-humans).
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (
      pyfinal: pyprev:
      {
        chardet = pyprev.chardet.overridePythonAttrs { doCheck = false; };
      }
      # pytest-timeout's test_disable_debugger_detection_flag[pdb] spawns pytest
      # under a pty with pexpect and waits for EOF after pdb.set_trace(); on
      # FreeBSD the child stays at the (Pdb) prompt and the test times out.
      # Native FreeBSD builds only, so cross-built paths are unchanged.
      // lib.optionalAttrs nativeFreeBSD {
        pytest-timeout = pyprev.pytest-timeout.overridePythonAttrs { doCheck = false; };
      }
    )
  ];
}
