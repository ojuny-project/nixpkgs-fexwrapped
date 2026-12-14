{
  description = "FEX-wrapped nixpkgs packages for aarch64 Linux";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    fex.url = "git+https://github.com/FEX-Emu/FEX?submodules=1";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs";
    nix-wrapper-modules.url = "github:nix-community/nix-wrapper-modules";
    nix-wrapper-modules.inputs.nixpkgs.follows = "nixpkgs";
  };

  outputs = inputs@{ self, nixpkgs, fex, flake-parts, nix-wrapper-modules, ... }:
    let
      rootLib = import ./lib {
        lib = nixpkgs.lib;
        inherit nixpkgs fex nix-wrapper-modules;
      };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = [ "x86_64-linux" "aarch64-linux" ];
      flake = {
        lib = rootLib;
        overlays.default = rootLib.overlay;
        legacyPackages = rootLib.legacyPackages;
        packages.aarch64-linux.fex = rootLib.fexPackage;
        checks = rootLib.checks;
      };
    };
}
