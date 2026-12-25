# Fixes for the experimental OpenBSD configurations.
final: prev: {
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
}
