# btxld links the BTX client programs (isoboot, gptboot, loader, ...) with
# the BTX kernel. It runs on the build machine, so on Linux it needs the
# FreeBSD compat headers (sys/endian.h, a.out.h, sys/elf32.h, ...).
{
  mkDerivation,
  compatIfNeeded,
}:
mkDerivation {
  path = "usr.sbin/btxld";
  extraPaths = [
    "sys/sys/elf32.h"
    "sys/sys/elf_common.h"
    "sys/sys/imgact_aout.h"
    "sys/x86/include"
    "sys/i386/include"
    "include/a.out.h"
  ];
  buildInputs = compatIfNeeded;
  MK_MAN = "no";
}
