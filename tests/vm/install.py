#!/usr/bin/env python3
# End-to-end install test: boot the ISO, run `nixbsd-install-to-disk` on a
# blank virtio disk, then boot the installed disk without the ISO.
#
# Usage: tests/vm/install.py install [ISO]   # fresh disk, install
#        tests/vm/install.py boot            # boot the installed disk
# The ISO defaults to `nix build .#images.freebsd-x86_64.iso.isoImage`. It
# installs the ISO's prebuilt `base` system, which must be in the binary
# cache (scripts/build-push.sh). Exits non-zero on failure.
import os
import subprocess
import sys

from common import Serial, iso_path, qemu_bin, uefi_args, workdir

ISO_ROOT_PASSWORD = "nixbsd"   # configurations/iso
BASE_ROOT_PASSWORD = "toor"    # configurations/base

disk = os.path.join(workdir(), "disk.qcow2")


def machine(cdrom=None):
    # The firmware variables must persist from install to boot: the installer
    # writes the boot entry there.
    # cache=writethrough: the VM is killed, not shut down, and with the
    # default writeback cache QEMU loses qcow2 metadata (the ESP's files).
    args = ["-m", "6G", "-smp", "4",
            "-drive", f"file={disk},if=none,id=hd0,format=qcow2,cache=writethrough"]
    if cdrom:
        args += ["-device", "virtio-blk-pci,drive=hd0", "-cdrom", cdrom, "-boot", "d"]
    else:
        args += ["-device", "virtio-blk-pci,drive=hd0,bootindex=1"]
    return args


def install(iso):
    if os.path.exists(disk):
        os.remove(disk)
    subprocess.run([qemu_bin("qemu-img"), "create", "-f", "qcow2", disk, "24G"],
                   check=True, capture_output=True)
    vm = Serial(uefi_args("install") + machine(iso), "install.log")
    try:
        vm.login(ISO_ROOT_PASSWORD)
        rc, out = vm.run("nixbsd-install-to-disk --yes /dev/vtbd0", timeout=3300)
        print(out[-3000:])
        if rc == 0:
            vm.run("umount /mnt/boot /mnt; sync")
        return rc == 0
    finally:
        vm.close()


def boot():
    # Reuse the variables written during `install` (do not reset them).
    from common import ovmf_dir
    vars_fd = os.path.join(workdir(), "vars-install.fd")
    args = ["-drive", f"if=pflash,format=raw,readonly=on,file={ovmf_dir()}/OVMF_CODE.fd",
            "-drive", f"if=pflash,format=raw,file={vars_fd}"] + machine()
    vm = Serial(args, "boot.log")
    try:
        vm.login(BASE_ROOT_PASSWORD)
        rc, out = vm.run("uname -sr; df -h /; ifconfig | grep 'inet '")
        print(out)
        return rc == 0 and "FreeBSD" in out
    finally:
        vm.close()


phase = sys.argv[1] if len(sys.argv) > 1 else "install"
if phase == "install":
    ok = install(iso_path(sys.argv[2] if len(sys.argv) > 2 else None))
elif phase == "boot":
    ok = boot()
else:
    sys.exit(f"unknown phase {phase!r}; use install or boot")
print("PASS" if ok else "FAIL")
sys.exit(0 if ok else 1)
