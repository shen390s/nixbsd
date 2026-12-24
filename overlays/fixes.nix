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
          f:
          !(
            lib.hasInfix "introspection" f
            || lib.hasInfix "gtk_doc" f
            || lib.hasInfix "gtk-doc" f
            || lib.hasPrefix "-Ddocs=" f
          )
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
    # xfce4-terminal
    vte = [
      "-Dgir=false"
      "-Dvapi=false"
      "-Ddocs=false"
    ];
    # mousepad
    gtksourceview4 = [
      "-Dgir=false"
      "-Dvapi=false"
    ];
    # mousepad
    gspell = [
      "-Dgobject_introspection=false"
      "-Dvapi=false"
      "-Dgtk_doc=false"
    ];
    # xfce4-settings, xfce4-notifyd
    gtk-layer-shell = [
      "-Dintrospection=false"
      "-Dvapi=false"
      "-Ddocs=false"
    ];
  };

  # Xfce's autotools packages compile GResources (icons as pixdata). Their
  # configure takes glib-compile-resources from gio-2.0.pc, which names the
  # *target's* binary, and a FreeBSD binary segfaults on the Linux build
  # machine. Use the build machine's tool, and its gdk-pixbuf loaders (the
  # setup hook points GDK_PIXBUF_MODULE_FILE at the target's; librsvg's
  # cache also lists gdk-pixbuf's own loaders, and adds SVG).
  withBuildPixbufLoaders =
    pkg:
    if crossNoEmulator then
      pkg.overrideAttrs (old: {
        makeFlags = (old.makeFlags or [ ]) ++ [
          "GLIB_COMPILE_RESOURCES=${lib.getDev prev.buildPackages.glib}/bin/glib-compile-resources"
        ];
        preBuild = (old.preBuild or "") + ''
          export GDK_PIXBUF_MODULE_FILE=${prev.buildPackages.librsvg.out}/lib/gdk-pixbuf-2.0/2.10.0/loaders.cache
        '';
      })
    else
      pkg;

  # A stand-in for plymouth, which is Linux-only. lightdm runs
  # `plymouth --ping` to see whether a boot splash is up; failing says no.
  noPlymouth = final.writeShellScriptBin "plymouth" "exit 1";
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

  # libxfce4windowing turns introspection off itself when it cannot run
  # target binaries, but then nothing provides the build machine's glib,
  # whose glib-genmarshal and glib-mkenums it needs.
  libxfce4windowing =
    if crossNoEmulator then
      prev.libxfce4windowing.overrideAttrs (old: {
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ prev.buildPackages.glib ];
      })
    else
      prev.libxfce4windowing;

  # libdbusmenu (xfce4-panel) forces introspection and Vala bindings on.
  libdbusmenu-gtk3 =
    if crossNoEmulator then
      prev.libdbusmenu-gtk3.overrideAttrs (old: {
        nativeBuildInputs =
          builtins.filter (
            d: !(lib.hasPrefix "gobject-introspection" (lib.getName d) || lib.getName d == "vala")
          ) (old.nativeBuildInputs or [ ])
          ++ [ prev.buildPackages.glib ];
        configureFlags = (old.configureFlags or [ ]) ++ [
          "--disable-introspection"
          "--disable-vala"
        ];
      })
    else
      prev.libdbusmenu-gtk3;

  # libxklavier's symbol list names marshallers that glib-genmarshal no
  # longer generates; GNU ld ignores that, lld (the FreeBSD linker) does not.
  libxklavier =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.libxklavier.overrideAttrs (old: {
        configureFlags = (old.configureFlags or [ ]) ++ [ "LDFLAGS=-Wl,--undefined-version" ];
      })
    else
      prev.libxklavier;

  # The following drop optional Linux-only dependencies on FreeBSD.

  # systemd is only used to install a user service file.
  xfce4-notifyd =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.xfce4-notifyd.overrideAttrs (old: {
        buildInputs = builtins.filter (d: lib.getName d != "systemd") (old.buildInputs or [ ]);
        mesonFlags = (old.mesonFlags or [ ]) ++ [ "-Dsystemd=disabled" ];
      })
    else
      prev.xfce4-notifyd;

  # libutempter needs utmp.h, which FreeBSD (utmpx only) does not have.
  xfce4-terminal =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.xfce4-terminal.overrideAttrs (old: {
        buildInputs = builtins.filter (d: lib.getName d != "libutempter") (old.buildInputs or [ ]);
        mesonFlags = (old.mesonFlags or [ ]) ++ [ "-Dlibutempter=disabled" ];
      })
    else
      prev.xfce4-terminal;

  # libgtop and gudev only feed the "About Xfce" system information page.
  # libgtop does not build for FreeBSD ("Could not find the definition of
  # 'struct msginfo'"), and gudev needs a working libudev.
  libxfce4ui =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.libxfce4ui.overrideAttrs (old: {
        buildInputs = builtins.filter (
          d:
          !builtins.elem (lib.getName d) [
            "libgtop"
            "libgudev"
          ]
        ) (old.buildInputs or [ ]);
      })
    else
      prev.libxfce4ui;

  # lightdm hard-codes plymouth (Linux-only) and busybox's rm. It talks to
  # AccountsService only over D-Bus, and AccountsService needs systemd.
  # Linux audit (libaudit) is optional.
  lightdm =
    if prev.stdenv.hostPlatform.isFreeBSD then
      (prev.lightdm.override {
        plymouth = noPlymouth;
        busybox = final.coreutils;
      }).overrideAttrs
        (old: {
          buildInputs = builtins.filter (
            d:
            !builtins.elem (lib.getName d) [
              "accountsservice"
              "audit"
            ]
          ) (old.buildInputs or [ ]);
          configureFlags = (old.configureFlags or [ ]) ++ [ "--disable-libaudit" ];
          # Language and territory names come from glibc-only locale items
          # (LC_IDENTIFICATION); when they are empty lightdm falls back to
          # the locale code, so use that path on FreeBSD.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace liblightdm-gobject/language.c \
              --replace-fail 'setlocale (LC_IDENTIFICATION, locale);' 'setlocale (LC_MESSAGES, locale);' \
              --replace-fail 'nl_langinfo (_NL_IDENTIFICATION_LANGUAGE)' '(gchar *) ""' \
              --replace-fail 'nl_langinfo (_NL_IDENTIFICATION_TERRITORY)' '(gchar *) ""'
            # FreeBSD has only utmpx, and pututxline() already records the
            # login in utx.log, so lightdm's legacy-utmp updwtmpx() is a no-op.
            substituteInPlace src/session-child.c \
              --replace-fail '#include <utmp.h>' "" \
              --replace-fail $'updwtmpx (const gchar *wtmp_file, struct utmpx *ut)\n{\n' $'updwtmpx (const gchar *wtmp_file, struct utmpx *ut)\n{\n#if 0\n' \
              --replace-fail $'    updwtmp (wtmp_file, &u);\n}' $'    updwtmp (wtmp_file, &u);\n#endif\n}'
          '';
        })
    else
      prev.lightdm;

  # On non-Linux systems nixpkgs passes no session_tracking option, so
  # polkit defaults to logind and requires libsystemd. ConsoleKit (as
  # ConsoleKit2 on FreeBSD) is only used over D-Bus at runtime.
  # The PAM agent helper's --socket-activated mode (systemd socket
  # activation) reads the caller's credentials with Linux's SO_PEERCRED;
  # build it only where that exists. The setuid helper path is unchanged.
  polkit =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.polkit.overrideAttrs (old: {
        mesonFlags = (old.mesonFlags or [ ]) ++ [ "-Dsession_tracking=ConsoleKit" ];
        postPatch = (old.postPatch or "") + ''
          substituteInPlace src/polkitagent/polkitagenthelper-pam.c \
            --replace-fail '  /* We are socket activated' $'#ifdef SO_PEERCRED\n  /* We are socket activated' \
            --replace-fail $'      uid = ucred.uid;\n    }\n  else\n' $'      uid = ucred.uid;\n    }\n  else\n#endif\n'
        '';
      })
    else
      prev.polkit;

  # gtk2 adds the X extension libraries (XInput etc.) only on Linux and
  # Darwin, but configure is passed --with-xinput=yes everywhere.
  # It also passes GCompareFunc where GCompareDataFunc is expected, which
  # clang 16+ (FreeBSD's compiler) rejects by default.
  gtk2 =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.gtk2.overrideAttrs (old: {
        env = (old.env or { }) // {
          NIX_CFLAGS_COMPILE = toString [
            (old.env.NIX_CFLAGS_COMPILE or "")
            "-Wno-error=incompatible-function-pointer-types"
            "-Wno-error=implicit-int"
            "-Wno-error=implicit-function-declaration"
            "-Wno-error=int-conversion"
          ];
        };
        propagatedBuildInputs = (old.propagatedBuildInputs or [ ]) ++ [
          final.libxcomposite
          final.libxcursor
          final.libxi
          final.libxrandr
          final.libxrender
        ];
      })
    else
      prev.gtk2;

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

  # xfwm4's configure requires xinerama, which nixpkgs only gets in
  # through gtk3 on Linux.
  xfwm4 =
    if prev.stdenv.hostPlatform.isFreeBSD then
      withBuildPixbufLoaders (
        prev.xfwm4.overrideAttrs (old: {
          buildInputs = (old.buildInputs or [ ]) ++ [ final.libxinerama ];
        })
      )
    else
      prev.xfwm4;

  xfce4-panel = withBuildPixbufLoaders prev.xfce4-panel;
  xfdesktop = withBuildPixbufLoaders prev.xfdesktop;
  xfce4-session = withBuildPixbufLoaders prev.xfce4-session;

  # xfce4-taskmanager's FreeBSD branch calls a bare find_library('kvm'),
  # which is not a meson function, and never links libkvm.
  xfce4-taskmanager =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.xfce4-taskmanager.overrideAttrs (old: {
        postPatch = (old.postPatch or "") + ''
          substituteInPlace meson.build \
            --replace-fail "    find_library('kvm')" "    libkvm = cc.find_library('kvm')"
          substituteInPlace src/meson.build \
            --replace-fail $'    libwnck,\n  ],' $'    libwnck,\n    libkvm,\n  ],'
        '';
      })
    else
      prev.xfce4-taskmanager;

  # gnome-icon-theme removes an empty share/locale tree that this build
  # does not create.
  gnome-icon-theme =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.gnome-icon-theme.overrideAttrs { postInstall = ''rm -rf "$out/share/locale"''; }
    else
      prev.gnome-icon-theme;

  # xf86-input-libinput includes <linux/input.h>; FreeBSD gets it from
  # evdev-proto, as libinput itself does.
  xf86-input-libinput =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.xf86-input-libinput.overrideAttrs (old: {
        buildInputs = (old.buildInputs or [ ]) ++ [ final.evdev-proto ];
      })
    else
      prev.xf86-input-libinput;

  # Thunar's gudev support (removable-media handling) is optional; gudev
  # needs a libudev, and libudev-zero does not build on FreeBSD.
  thunar-unwrapped =
    if prev.stdenv.hostPlatform.isFreeBSD then
      withBuildPixbufLoaders (
        prev.thunar-unwrapped.overrideAttrs (old: {
          buildInputs = builtins.filter (d: lib.getName d != "libgudev") (old.buildInputs or [ ]);
        })
      )
    else
      prev.thunar-unwrapped;

  # Mesa: lm-sensors (gallium HUD) and libudev-zero are Linux-only, and
  # FreeBSD's libc already provides libelf, so elfutils is not needed.
  # nixpkgs' gallium-extra-hud=true makes lm-sensors required.
  # nixpkgs also enables every driver; the ARM/SoC ones (freedreno, asahi,
  # panfrost, ...) use Linux-only ioctls. Build the x86 drivers FreeBSD's
  # own mesa port ships, and drop Teflon (an NPU delegate for those SoCs)
  # and amdgpu-virtio.
  mesa =
    if prev.stdenv.hostPlatform.isFreeBSD then
      (prev.mesa.override {
        galliumDrivers = [
          "crocus"
          "i915"
          "iris"
          "llvmpipe"
          "r300"
          "r600"
          "radeonsi"
          "softpipe"
          "svga"
          "virgl"
          "zink"
        ];
        vulkanDrivers = [
          "amd"
          "intel"
          "intel_hasvk"
          "swrast"
        ];
      }).overrideAttrs
        (old: {
          # FreeBSD defines CLOCK_BOOTTIME as CLOCK_MONOTONIC, which makes
          # these two switch cases duplicates.
          postPatch = (old.postPatch or "") + ''
            substituteInPlace src/intel/common/xe/intel_gem.c \
              --replace-fail $'#ifdef CLOCK_BOOTTIME\n   case CLOCK_BOOTTIME:' \
                             $'#if defined(CLOCK_BOOTTIME) && CLOCK_BOOTTIME != CLOCK_MONOTONIC\n   case CLOCK_BOOTTIME:'
            # FreeBSD's fortified <string.h> makes memcpy a function-like
            # macro, and the compound literals' commas split its arguments.
            substituteInPlace src/gallium/auxiliary/vl/vl_csc.c \
              --replace-fail 'memcpy(matrix, &(vl_csc_matrix)' '(memcpy)(matrix, &(vl_csc_matrix)'
            # FreeBSD has no CLOCK_MONOTONIC_RAW.
            substituteInPlace src/vulkan/wsi/wsi_common_wayland.c \
              --replace-fail 'clock_id != CLOCK_MONOTONIC && clock_id != CLOCK_MONOTONIC_RAW' 'clock_id != CLOCK_MONOTONIC' \
              --replace-fail $'      case CLOCK_MONOTONIC_RAW:\n         return VK_TIME_DOMAIN_CLOCK_MONOTONIC_RAW_KHR;\n' ""
          '';
          # Without the d3d12/Microsoft drivers some outputs (spirv2dxil)
          # stay empty, and fixup removes empty directories; create them last
          # so the build still produces every output.
          postFixup = (old.postFixup or "") + ''
            mkdir -p "$spirv2dxil" "$opencl"
          '';
          mesonFlags =
            builtins.filter (
              f:
              !builtins.any (p: lib.hasPrefix p f) [
                "-Dgallium-extra-hud="
                "-Dteflon="
                "-Damdgpu-virtio="
                "-Dfreedreno-kmds="
              ]
            ) (old.mesonFlags or [ ])
            ++ [
              "-Dgallium-extra-hud=false"
              "-Dlmsensors=disabled"
              "-Dteflon=false"
              "-Damdgpu-virtio=false"
            ];
          buildInputs = builtins.filter (
            d:
            !builtins.elem (lib.getName d) [
              "lm-sensors"
              "libudev-zero"
              "elfutils"
            ]
          ) (old.buildInputs or [ ]);
        })
    else
      prev.mesa;

  # libinput's Lua plugins are optional, and Lua's FreeBSD make target
  # forces CC=cc, which does not exist when cross-compiling.
  libinput =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.libinput.override { luaSupport = false; }
    else
      prev.libinput;

  # xdg-screensaver only needs `ps -p`, which FreeBSD's own ps provides;
  # procps does not build for FreeBSD.
  xdg-utils =
    if prev.stdenv.hostPlatform.isFreeBSD then
      prev.xdg-utils.override { procps = final.freebsd.bin; }
    else
      prev.xdg-utils;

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
      withBuildPixbufLoaders (
        (prev.xfce4-settings.override { withColord = false; }).overrideAttrs (old: {
          buildInputs = builtins.filter (d: lib.getName d != "xapp") (old.buildInputs or [ ]);
        })
      )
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
