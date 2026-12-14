{ lib, hostPkgs ? null, fexInput, hostSystem, packageAttr ? "default", interpreterName ? "FEXInterpreter" }:
let
  hostPackages =
    if builtins.hasAttr "packages" fexInput && builtins.hasAttr hostSystem fexInput.packages then
      fexInput.packages.${hostSystem}
    else
      throw "nixpkgs-fexwrapped: FEX input has no packages for ${hostSystem}";
  package =
    if builtins.hasAttr packageAttr hostPackages then
      hostPackages.${packageAttr}
    else
      throw "nixpkgs-fexwrapped: FEX input has no packages.${hostSystem}.${packageAttr}";
in
{
  name = "fex";
  inherit package;
  interpreter = "${package}/bin/${interpreterName}";
  inherit interpreterName;
  supportedHostSystems = [ "aarch64-linux" ];
  supportedGuestSystems = [ "x86_64-linux" ];
  supportsArgv0 = false;
  env = rootfs: {
    FEX_ROOTFS = rootfs;
  };
}
