# Tests

Run from the repository root.

* `tests/installer/install-to-disk.sh`: checks `nixbsd-install-to-disk`'s option
  handling with stubbed FreeBSD tools (no VM, runs on Linux in seconds).
* `tests/vm/boot-iso.py [ISO]`: boots the ISO under SeaBIOS and OVMF (UEFI), each with
  an IDE and a SATA CD-ROM, and checks that the live system reaches `login:`.
* `tests/vm/install.py install [ISO]`, then `tests/vm/install.py boot`: installs the ISO's
  prebuilt `base` system to a blank virtio disk with `nixbsd-install-to-disk`, then boots
  that disk. The `base` closure must be in the binary cache
  ([scripts/build-push.sh](../scripts/build-push.sh)).

The VM tests use QEMU and OVMF from nixpkgs (override with `QEMU=/path/to/qemu-system-x86_64`
and `OVMF=/path/to/OVMF/FV`), use KVM when `/dev/kvm` is writable, and keep disks and serial
logs in `.vmtest/` (set `NIXBSD_VMTEST_DIR` to change it). Each exits non-zero on failure.
