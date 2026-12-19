# Package fixes for FreeBSD/cross-compilation issues
final: prev: {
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
  tzdata =
    if prev.stdenv.buildPlatform.isFreeBSD && prev.stdenv.hostPlatform.isFreeBSD then
      prev.tzdata.overrideAttrs { doCheck = false; }
    else
      prev.tzdata;

  # chardet's test suite has a test with a 60s pytest-timeout that fails
  # under build load (test_encoding_detection_all). It is only needed on the
  # build platform for the Nix manual (via json-schema-for-humans).
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (pyfinal: pyprev: {
      chardet = pyprev.chardet.overridePythonAttrs { doCheck = false; };
    })
  ];
}
