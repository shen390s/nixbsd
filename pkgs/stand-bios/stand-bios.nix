# FreeBSD's BIOS boot chain for x86 (stand/i386): btx, mbr/pmbr, boot0,
# boot2, gptboot, cdboot, isoboot and the BIOS loader (loader_lua). These are
# 32-bit (partly 16-bit) programs even on amd64, linked with custom scripts.
#
# Modelled on nixpkgs' freebsd stand-efi, which already builds the 32-bit
# libraries (libsa32, liblua32) the BIOS loader links against.
{
  lib,
  stdenv,
  mkDerivation,
  include,
  buildPackages,
  freebsd-lib,
  vtfontcvt,
  elfcopy,
  btxld,
}:
let
  hostArchBsd = freebsd-lib.mkBsdArch stdenv;
in
mkDerivation {
  pname = "stand-bios";
  path = "stand/i386";
  extraPaths = [
    "contrib/bzip2"
    "contrib/llvm-project/compiler-rt/lib/builtins"
    "contrib/lua"
    "contrib/pnglite"
    "contrib/terminus"
    "lib/libc"
    "lib/liblua"
    "libexec/flua"
    "stand"
    "sys"
  ];
  extraNativeBuildInputs = [
    vtfontcvt
    elfcopy
    btxld
  ];

  makeFlags = [
    # Boot blocks are raw binaries, not ELF: install must not strip them.
    "STRIP="
    "MK_MAN=no"
    "MK_TESTS=no"
    # Keep the prototype small: Lua loader only, no Forth, ZFS or PXE.
    "MK_FORTH=no"
    "MK_LOADER_ZFS=no"
    "MK_LOADER_PXEBOOT=no"
    "OBJCOPY=${lib.getBin buildPackages.binutils-unwrapped}/bin/${buildPackages.binutils-unwrapped.targetPrefix}objcopy"
  ]
  ++ lib.optional (!stdenv.hostPlatform.isFreeBSD) "MK_WERROR=no";

  hardeningDisable = [
    "stackprotector"
    "fortify"

  ];

  preBuild = ''
    NIX_CFLAGS_COMPILE+=" -I${include}/include -I$BSDSRCDIR/sys/sys -I$BSDSRCDIR/sys/${hostArchBsd}/include -fno-stack-protector"
    export NIX_CFLAGS_COMPILE

    make -C $BSDSRCDIR/stand/libsa32 $makeFlags
    make -C $BSDSRCDIR/stand/liblua32 $makeFlags
  '';

  postPatch = ''
    sed -E -i -e 's|/bin/pwd|${buildPackages.coreutils}/bin/pwd|' $BSDSRCDIR/stand/defs.mk
    # boot2 (the 8 KiB bsdlabel/UFS boot block) comes out ~500 bytes too
    # big with this compiler. It is only needed for MBR+bsdlabel disks;
    # GPT disks use gptboot and CDs use cdboot/isoboot.
    sed -i -e 's/boot0sio boot2 cdboot/boot0sio cdboot/' $BSDSRCDIR/stand/i386/Makefile
    # The BTX startup code zeroes [_edata, _end) as BSS. lld places orphan
    # sections such as the loader's command table (set_Xcommand_set) after
    # .data but past the `_edata = .` assignment, so they were wiped at
    # startup and every loader command was "unknown". Define _edata at the
    # start of .bss instead, after any such sections.
    sed -i \
      -e 's|^  _edata = \.; PROVIDE (edata = \.);$||' \
      -e 's|^  \.bss : { \*(\.bss \.bss\.\*) }$|  .bss : { _edata = .; PROVIDE (edata = .); *(.bss .bss.*) }|' \
      $BSDSRCDIR/stand/i386/boot.ldscript
    grep -q '_edata = .; PROVIDE (edata = .); \*(.bss' $BSDSRCDIR/stand/i386/boot.ldscript
  '';

  postInstall = ''
    # Keep the ELF of the loader for inspection (symbols, linker sets).
    mkdir -p $out/lib/debug
    cp loader_lua/loader_lua.sym $out/lib/debug/ 2>/dev/null || true
    mkdir -p $out/bin/lua
    cp $BSDSRCDIR/stand/lua/*.lua $out/bin/lua
    cp -r $BSDSRCDIR/stand/defaults $out/bin/defaults
  '';

  # Same reason; the loaders are already stripped by their own build.
  dontStrip = true;

  meta.platforms = lib.platforms.freebsd;
}
