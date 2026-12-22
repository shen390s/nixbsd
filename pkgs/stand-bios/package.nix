# BIOS (legacy x86) FreeBSD boot loaders, built in the freebsd package scope.
# See ./stand-bios.nix.
{ freebsd, buildPackages }:
freebsd.callPackage ./stand-bios.nix {
  # Build-machine tool, from the build platform's freebsd scope.
  btxld = buildPackages.freebsd.callPackage ./btxld.nix { };
}
