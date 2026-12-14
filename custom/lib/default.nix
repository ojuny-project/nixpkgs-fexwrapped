{ lib, autowrapLib, nix-wrapper-modules ? null }:
rec {
  inherit (autowrapLib) annotate mkRootfs mkWrapper mkWrapperScript;

  mkPackage = args:
    autowrapLib.mkPackage (args // {
      source = args.source or "custom";
    });
  mkFexPackage = mkPackage;
  wrapGuest = mkPackage;

  wrapperLib =
    if nix-wrapper-modules == null then null else nix-wrapper-modules.lib;
  wrapperModules =
    if nix-wrapper-modules == null then { } else nix-wrapper-modules.wrapperModules or { };

  evalWrapperModule = { pkgs, modules ? [ ] }:
    if nix-wrapper-modules == null then
      throw "nixpkgs-fexwrapped: nix-wrapper-modules input is not available"
    else
      nix-wrapper-modules.lib.evalPackage (lib.toList modules ++ [ { inherit pkgs; } ]);

  evalWrapperConfig = { pkgs, modules ? [ ] }:
    if nix-wrapper-modules == null then
      throw "nixpkgs-fexwrapped: nix-wrapper-modules input is not available"
    else
      nix-wrapper-modules.lib.wrapPackage (lib.toList modules ++ [ { inherit pkgs; } ]);
}
