# Package fixes for FreeBSD/cross-compilation issues
final: prev:
let
  inherit (prev) lib;
  # True when building on FreeBSD for FreeBSD (e.g. nixos-install in the live
  # ISO). Cross builds from Linux skip checks anyway, so overrides gated on
  # this leave cross-built store paths, and the binary cache, untouched.
  nativeFreeBSD = prev.stdenv.buildPlatform.isFreeBSD && prev.stdenv.hostPlatform.isFreeBSD;
in
{
  # SQLite's doCheck runs the "devtest" target which executes tests via Tcl.
  # These tests fail on FreeBSD (test infrastructure issues) and also when
  # cross-compiling (can't run target binaries on build host).
  sqlite = prev.sqlite.overrideAttrs (old: {
    doCheck = false;
  });

  # tzdata's "now.ck" check fails once the build date is past a recorded
  # transition ("zones America/Phoenix and America/Vancouver identical from
  # now on"). Cross builds never run checks, so only disable them for native
  # FreeBSD builds; this keeps cross-built store paths (and the binary
  # cache) unchanged.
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
