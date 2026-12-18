# Package fixes for FreeBSD/cross-compilation issues
final: prev: {
  # SQLite's doCheck runs the "devtest" target which executes tests via Tcl.
  # These tests fail on FreeBSD (test infrastructure issues) and also when
  # cross-compiling (can't run target binaries on build host).
  sqlite = prev.sqlite.overrideAttrs (old: {
    doCheck = false;
  });

  # chardet's test suite has a test with a 60s pytest-timeout that fails
  # under build load (test_encoding_detection_all). It is only needed on the
  # build platform for the Nix manual (via json-schema-for-humans).
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (pyfinal: pyprev: {
      chardet = pyprev.chardet.overridePythonAttrs { doCheck = false; };
    })
  ];
}
