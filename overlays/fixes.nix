# Package fixes for the FreeBSD base system (and cross-compiling it).
# Desktop fixes live in desktop.nix, OpenBSD ones in openbsd.nix.
final: prev:
let
  inherit (prev) lib;
  # True when building on FreeBSD for FreeBSD (e.g. nixos-install in the live
  # ISO). Cross builds from Linux skip checks anyway, so overrides gated on
  # this leave cross-built store paths, and the binary cache, untouched.
  nativeFreeBSD = prev.stdenv.buildPlatform.isFreeBSD && prev.stdenv.hostPlatform.isFreeBSD;

in
{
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

  # libdvdcss 1.5.0's CPRM functions (ioctl_ReadCPRMMediaId and
  # ioctl_ReadCPRMMKBPack) have no BSD branch and hit `#error "DVD ioctls
  # are unavailable on this system"`. Every other ioctl has a BSD branch,
  # so on FreeBSD only these two reach that `#else`: make it report the
  # operation as unsupported instead.
  libdvdcss =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.libdvdcss.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace src/ioctl.c \
            --replace-fail '#   error "DVD ioctls are unavailable on this system"' 'i_ret = -1;'
        '';
      })
    else
      prev.libdvdcss;

  # gfortran is only used for FFTW's Fortran wrappers, and GCC does not
  # configure for an unversioned FreeBSD target ("Specify the major version
  # number of the targeted FreeBSD release").
  fftw =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.fftw.overrideAttrs (old: {
        nativeBuildInputs = builtins.filter (d: !lib.hasInfix "gfortran" (lib.getName d)) (
          old.nativeBuildInputs or [ ]
        );
        configureFlags = (old.configureFlags or [ ]) ++ [ "--disable-fortran" ];
      })
    else
      prev.fftw;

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
