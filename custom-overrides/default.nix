{ lib }:
{
  evaluate = {
    files,
    inventory,
    isKnownPackage,
    argsFor,
    postProcess ? (name: drv: drv),
  }:
    let
      names = builtins.attrNames files;
      aliasNames = builtins.filter (name: builtins.hasAttr name inventory.aliases) names;
      unknownNames = builtins.filter (name: !(isKnownPackage name)) names;
      validation =
        if aliasNames != [ ] then
          throw "nixpkgs-fexwrapped: custom-overrides modules keyed by alias names: ${lib.concatStringsSep ", " aliasNames}"
        else if unknownNames != [ ] then
          throw "nixpkgs-fexwrapped: custom-overrides modules target unknown packages: ${lib.concatStringsSep ", " unknownNames}"
        else
          true;

      evalOne = name:
        let module = import files.${name}; in
        if !(lib.isFunction module) then
          throw "nixpkgs-fexwrapped: custom-overrides module ${name} must be a function"
        else
          let
            rawResult = module (argsFor name);
            result = postProcess name rawResult;
          in
          if !(lib.isDerivation result) then
            throw "nixpkgs-fexwrapped: custom-overrides module ${name} must return a derivation"
          else
            result;

      results = lib.genAttrs names evalOne;
    in
    builtins.seq validation results;
}
