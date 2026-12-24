# Shared helpers for the QEMU tests in this directory.
#
# Tools are taken from $QEMU (path to qemu-system-x86_64) and $OVMF (the
# OVMF "FV" directory) when set, otherwise built from nixpkgs. Disks,
# firmware variables and serial logs go to $NIXBSD_VMTEST_DIR (default
# ./.vmtest, git-ignored).
import os
import re
import select
import subprocess
import time


def _nix_out(installable):
    return subprocess.run(
        ["nix", "build", "--no-link", "--print-out-paths", installable],
        check=True, capture_output=True, text=True,
    ).stdout.split()[0]


def iso_path(arg=None):
    """The ISO file to test: `arg`, or the flake's ISO built at HEAD.

    A directory (e.g. a result symlink) is searched for a single *.iso.
    Exits with a message if no ISO file exists, instead of letting QEMU
    boot an empty CD-ROM and time out.
    """
    import glob
    import sys

    path = arg or subprocess.run(
        ["nix", "build", "--no-link", "--print-out-paths", "--accept-flake-config",
         ".#images.freebsd-x86_64.iso.isoImage"],
        check=True, capture_output=True, text=True,
    ).stdout.split()[0]
    if os.path.isdir(path):
        found = glob.glob(os.path.join(path, "**", "*.iso"), recursive=True)
        if len(found) != 1:
            sys.exit(f"{path}: expected one *.iso inside, found {len(found)}")
        path = found[0]
    if not os.path.isfile(path):
        sys.exit(f"{path}: ISO not found (garbage-collected?)")
    return path


def qemu_bin(name="qemu-system-x86_64"):
    q = os.environ.get("QEMU")
    if q:
        return os.path.join(os.path.dirname(q), name)
    return os.path.join(_nix_out("nixpkgs#qemu"), "bin", name)


def ovmf_dir():
    return os.environ.get("OVMF") or os.path.join(_nix_out("nixpkgs#OVMF.fd"), "FV")


def workdir():
    d = os.path.abspath(os.environ.get("NIXBSD_VMTEST_DIR", ".vmtest"))
    os.makedirs(d, exist_ok=True)
    return d


def kvm_args():
    return ["-enable-kvm", "-cpu", "host"] if os.access("/dev/kvm", os.W_OK) else []


def uefi_args(name):
    """pflash drives for OVMF with a fresh, writable copy of the variables."""
    f = ovmf_dir()
    vars_fd = os.path.join(workdir(), f"vars-{name}.fd")
    subprocess.run(["cp", os.path.join(f, "OVMF_VARS.fd"), vars_fd], check=True)
    os.chmod(vars_fd, 0o644)
    return [
        "-drive", f"if=pflash,format=raw,readonly=on,file={f}/OVMF_CODE.fd",
        "-drive", f"if=pflash,format=raw,file={vars_fd}",
    ]


class Serial:
    """A QEMU process whose serial console is stdin/stdout."""

    def __init__(self, args, log_name):
        self.p = subprocess.Popen(
            [qemu_bin()] + kvm_args()
            + ["-nographic", "-serial", "stdio", "-monitor", "none", "-nic", "user"] + args,
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        )
        self.buf = b""
        self.log = open(os.path.join(workdir(), log_name), "wb")

    def read(self, seconds):
        end = time.time() + seconds
        while time.time() < end:
            r, _, _ = select.select([self.p.stdout], [], [], 0.5)
            if r:
                d = os.read(self.p.stdout.fileno(), 65536)
                if not d:
                    return
                self.buf += d
                self.log.write(d)
                self.log.flush()

    def send(self, text):
        self.p.stdin.write(text.encode())
        self.p.stdin.flush()

    def wait_for(self, pattern, seconds, start=0):
        """Wait until regex `pattern` (bytes) appears after offset `start`."""
        end = time.time() + seconds
        while time.time() < end:
            m = re.search(pattern, self.buf[start:])
            if m:
                return m
            self.read(1)
        return re.search(pattern, self.buf[start:])

    def login(self, password, timeout=300):
        if not self.wait_for(rb"login:", timeout):
            raise RuntimeError("no login prompt")
        time.sleep(3)
        self.send("root\n")
        self.wait_for(rb"assword", 20)
        self.send(password + "\n")
        time.sleep(5)

    def run(self, cmd, timeout=60):
        """Run a shell command and return its output (via an end marker)."""
        mark = len(self.buf)
        tag = f"__END_{int(time.time() * 1000)}__"
        self.send(f"{cmd}; echo {tag}=$?\n")
        m = self.wait_for(rf"{tag}=(\d+)\r?\n".encode(), timeout, mark)
        out = self.buf[mark:].decode(errors="replace")
        return (int(m.group(1)) if m else None), out

    def close(self):
        self.p.kill()
        self.p.wait()
