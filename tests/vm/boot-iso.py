#!/usr/bin/env python3
# Boot an ISO under SeaBIOS (legacy) and OVMF (UEFI), each with an IDE and a
# SATA CD-ROM, and check that the live system reaches its login prompt.
#
# Usage: tests/vm/boot-iso.py [ISO]
#   ISO defaults to `nix build .#images.freebsd-x86_64.iso.isoImage`.
# Under SeaBIOS the loader menu is escaped to set a serial console, since
# the BIOS loader uses the video console by default.
# Exits non-zero if any combination fails.
import sys
import time

from common import Serial, iso_path, uefi_args

iso = iso_path(sys.argv[1] if len(sys.argv) > 1 else None)

cds = {
    "ide": ["-machine", "pc", "-cdrom", iso, "-boot", "d"],
    "sata": ["-machine", "q35",
             "-drive", f"file={iso},if=none,id=cd0,media=cdrom,readonly=on",
             "-device", "ide-cd,drive=cd0,bus=ide.0,bootindex=1"],
}
failures = 0
for fw in ["bios", "uefi"]:
    for cd, cdargs in cds.items():
        name = f"{fw}-{cd}"
        args = ["-m", "4G", "-smp", "2"] + (uefi_args(name) if fw == "uefi" else []) + cdargs
        vm = Serial(args, f"boot-{name}.log")
        t0 = time.time()
        try:
            if fw == "bios" and vm.wait_for(rb"Autoboot in", 120):
                # The BIOS loader defaults to the video console only; add
                # the serial console so the login prompt shows up here.
                vm.send("3")
                if vm.wait_for(rb"OK ", 30):
                    mark = len(vm.buf)
                    vm.send('set console="comconsole vidconsole"\r')
                    vm.wait_for(rb"OK", 10, mark)
                    time.sleep(2)
                    for c in "boot\r":   # the reinitialised console drops fast input
                        vm.send(c)
                        time.sleep(0.3)
            m = vm.wait_for(rb"login:|[Ff]ailed to load kernel|can't load|"
                            rb"[Cc]ould not read|[Nn]o bootable|mountroot>", 240)
        finally:
            vm.close()
        ok = bool(m) and m.group() == b"login:"
        failures += not ok
        loader = ("BIOS" if b"BTX loader" in vm.buf else
                  "EFI" if b"EFI loader" in vm.buf else "?")
        result = "ok" if ok else (m.group().decode() if m else "timeout")
        print(f"{name}: {result} after {time.time() - t0:.0f}s ({loader} loader)", flush=True)
sys.exit(1 if failures else 0)
