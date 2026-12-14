{ lib }:
{
  evaluate = {
    files,
    inventory,
    argsFor,
    postProcess ? (name: drv: drv),
  }:
    let
      names = builtins.attrNames files;
      aliasNames = builtins.filter (name: builtins.hasAttr name inventory.aliases) names;
      unknownNames = builtins.filter
        (name: !(builtins.hasAttr name inventory.packages))
        names;
      nativeNames = builtins.filter
        (name: builtins.hasAttr name inventory.nativeSet)
        names;
      validation =
        if aliasNames != [ ] then
          throw "nixpkgs-fexwrapped: custom modules keyed by alias names: ${lib.concatStringsSep ", " aliasNames}"
        else if unknownNames != [ ] then
          throw "nixpkgs-fexwrapped: custom modules target unknown packages: ${lib.concatStringsSep ", " unknownNames}"
        else if nativeNames != [ ] then
          throw "nixpkgs-fexwrapped: custom modules target native aarch64 packages: ${lib.concatStringsSep ", " nativeNames}. Use custom-overrides instead."
        else
          true;

      evalOne = name:
        let module = import files.${name}; in
        if !(lib.isFunction module) then
          throw "nixpkgs-fexwrapped: custom module ${name} must be a function"
        else
          let
            rawResult = module (argsFor name);
            result = postProcess name rawResult;
          in
          if !(lib.isDerivation result) then
            throw "nixpkgs-fexwrapped: custom module ${name} must return a derivation"
          else
            result;

      results = lib.genAttrs names evalOne;
    in
    builtins.seq validation results;
}
