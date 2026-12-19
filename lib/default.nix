{ lib, nixpkgs, fex, nix-wrapper-modules ? null }:
let
  nativeLib = import ../native { inherit lib; };
  autowrapLib = import ../autowrap { inherit lib; };
  customLib = import ../custom/lib { inherit lib autowrapLib nix-wrapper-modules; };
  overridesLib = import ../custom-overrides/lib { inherit lib autowrapLib; };
  customEvaluator = import ../custom { inherit lib; };
  overridesEvaluator = import ../custom-overrides { inherit lib; };

  targets = {
    x86_64-linux = {
      hostSystem = "x86_64-linux";
      guestSystem = "x86_64-linux";
      backend = "identity";
      backendOptions = { };
    };
    aarch64-linux = {
      hostSystem = "aarch64-linux";
      guestSystem = "x86_64-linux";
      backend = "fex";
      backendOptions = {
        fex = {
          packageAttr = "default";
          interpreterName = "FEXInterpreter";
        };
      };
    };
  };

  discoverModules = dir:
    let
      entries = builtins.readDir dir;
      entryNames = builtins.attrNames entries;
      isFileModule = name:
        entries.${name} == "regular"
        && name != "default.nix"
        && lib.hasSuffix ".nix" name;
      fileModuleNames = builtins.filter isFileModule entryNames;
      dirModuleNames = builtins.filter (name:
        entries.${name} == "directory"
        && name != "lib"
        && builtins.pathExists (dir + "/${name}/default.nix")
      ) entryNames;
      entriesList =
        map (file: {
          name = lib.removeSuffix ".nix" file;
          path = dir + "/${file}";
        }) fileModuleNames
        ++ map (name: {
          name = name;
          path = dir + "/${name}/default.nix";
        }) dirModuleNames;
      grouped = builtins.foldl' (acc: entry:
        acc // {
          ${entry.name} = (acc.${entry.name} or [ ]) ++ [ entry.path ];
        }
      ) { } entriesList;
      duplicates = builtins.filter
        (name: builtins.length grouped.${name} > 1)
        (builtins.attrNames grouped);
    in
    if duplicates != [ ] then
      throw "nixpkgs-fexwrapped: duplicate module definitions for: ${lib.concatStringsSep ", " duplicates}"
    else
      builtins.mapAttrs (_: paths: builtins.head paths) grouped;

  mkBackend = { targetName, fexInput ? fex }:
    let target = targets.${targetName}; in
    if target.backend == "identity" then
      null
    else if target.backend == "fex" then
      import ../autowrap/backends/fex.nix {
        inherit lib;
        hostPkgs = null;
        fexInput = fexInput;
        hostSystem = target.hostSystem;
        packageAttr = target.backendOptions.fex.packageAttr or "default";
        interpreterName = target.backendOptions.fex.interpreterName or "FEXInterpreter";
      }
    else
      throw "nixpkgs-fexwrapped: unknown backend ${target.backend}";

  safeGet = pkgs: name:
    if !(builtins.isAttrs pkgs) || !(builtins.hasAttr name pkgs) then
      null
    else
      let result = builtins.tryEval pkgs.${name}; in
      if result.success && lib.isDerivation result.value then result.value else null;

  mkRoute = {
    targetName ? "aarch64-linux",
    hostBase,
    guestBase,
    packagePkgs,
    final,
    prev,
    fexInput ? fex,
    manifest ? null,
    inventory ? null,
    checkHostDrv ? false,
    checkGuestDrv ? false,
    customDir ? ../custom,
    overridesDir ? ../custom-overrides,
  }:
    let
      target = targets.${targetName};
      backend = mkBackend { inherit targetName fexInput; };
      inv =
        if inventory != null then
          inventory
        else
          nativeLib.mkInventory {
            hostPkgs = hostBase;
            guestPkgs = guestBase;
            inherit (target) hostSystem guestSystem;
            nixpkgsRev = nixpkgs.rev or null;
            inherit manifest checkHostDrv checkGuestDrv;
          };

      customFiles = discoverModules customDir;
      overrideFiles = discoverModules overridesDir;
      customNames = builtins.attrNames customFiles;
      overrideNames = builtins.attrNames overrideFiles;
      conflicts = builtins.filter (name: builtins.hasAttr name customFiles) overrideNames;
      conflictsValidation =
        if conflicts != [ ] then
          throw "nixpkgs-fexwrapped: packages have both custom and custom-overrides modules: ${lib.concatStringsSep ", " conflicts}"
        else
          true;

      baseRootfs = autowrapLib.mkRootfs {
        pkgs = packagePkgs;
        guestPkgs = guestBase;
        name = "nixpkgs-fexwrapped-rootfs";
      };

      customResults = customEvaluator.evaluate {
        files = customFiles;
        inventory = inv;
        argsFor = name: {
          inherit lib;
          pkgs = final;
          base = hostBase;
          guestPkgs = guestBase;
          guest = safeGet guestBase name;
          inherit name;
          hostSystem = target.hostSystem;
          guestSystem = target.guestSystem;
          fex = backend;
          rootfs = baseRootfs;
          helpers = customLib;
        };
        postProcess = name: drv:
          let existingSource = ((drv.meta or { }).fexwrapped or { }).source or null; in
          if existingSource != null then
            drv
          else
            autowrapLib.annotate {
              inherit drv;
              source = "custom";
              details = {
                guestName = name;
                guestSystem = target.guestSystem;
                resultKind = "fex";
              };
            };
      };

      overrideResults = overridesEvaluator.evaluate {
        files = overrideFiles;
        inventory = inv;
        isKnownPackage = name:
          (builtins.isAttrs hostBase && builtins.hasAttr name hostBase)
          || (builtins.isAttrs guestBase && builtins.hasAttr name guestBase);
        argsFor = name: {
          inherit lib;
          pkgs = final;
          base = hostBase;
          prev = prev;
          guestPkgs = guestBase;
          native = safeGet prev name;
          guest = safeGet guestBase name;
          inherit name;
          hostSystem = target.hostSystem;
          guestSystem = target.guestSystem;
          fex = backend;
          rootfs = baseRootfs;
          helpers = overridesLib;
        };
        postProcess = name: drv:
          let existingSource = ((drv.meta or { }).fexwrapped or { }).source or null; in
          if existingSource != null then
            drv
          else
            autowrapLib.annotate {
              inherit drv;
              source = "custom-override";
              details = {
                guestName = name;
                guestSystem = target.guestSystem;
              };
            };
      };

      autoNames = builtins.filter
        (name: !(builtins.hasAttr name customFiles) && !(builtins.hasAttr name overrideFiles))
        inv.nonNative;
      autoResults = lib.genAttrs autoNames (name:
        let guest = safeGet guestBase name; in
        if guest == null then
          throw "nixpkgs-fexwrapped: autowrap target ${name} has no guest derivation"
        else
          autowrapLib.mkPackage {
            pkgs = packagePkgs;
            inherit (target) hostSystem guestSystem;
            backend = backend;
            rootfs = baseRootfs;
            inherit name guest;
            source = "autowrap";
          });

      canonicalReplacements = overrideResults // customResults // autoResults;
      expandAliases = replacements:
        builtins.foldl' (acc: alias:
          let canonical = inv.aliases.${alias}; in
          if builtins.hasAttr canonical replacements then
            acc // { ${alias} = replacements.${canonical}; }
          else
            acc
        ) replacements (builtins.attrNames inv.aliases);
      validated = conflictsValidation;
    in
    {
      inventory = inv;
      inherit backend canonicalReplacements baseRootfs;
      selections = {
        inherit customNames overrideNames autoNames;
        native = inv.native;
        nonNative = inv.nonNative;
      };
      rootfs = baseRootfs;
      replacements = builtins.seq validated (expandAliases canonicalReplacements);
    };

  x86Pkgs = nixpkgs.legacyPackages.x86_64-linux;
  aarch64Base = nixpkgs.legacyPackages.aarch64-linux;
  # Inventory probing touches every guest attribute; Nixpkgs deprecated aliases
  # warn on access, so keep the guest set on current attribute names only.
  guestBase = import nixpkgs {
    system = "x86_64-linux";
    config.allowAliases = false;
  };

  overlay = final: prev:
    let system = prev.stdenv.hostPlatform.system; in
    if system == "x86_64-linux" then
      { }
    else if system == "aarch64-linux" then
      (mkRoute {
        targetName = "aarch64-linux";
        hostBase = aarch64Base;
        guestBase = guestBase;
        packagePkgs = prev;
        final = final;
        prev = prev;
        fexInput = fex;
      }).replacements
    else
      { };

  aarch64Pkgs = import nixpkgs {
    system = "aarch64-linux";
    overlays = [ overlay ];
  };

  fexBackendAarch64 = mkBackend { targetName = "aarch64-linux"; fexInput = fex; };

  routeAarch64ForChecks = mkRoute {
    targetName = "aarch64-linux";
    hostBase = aarch64Base;
    guestBase = guestBase;
    packagePkgs = aarch64Base;
    final = aarch64Base;
    prev = aarch64Base;
    fexInput = fex;
  };

  baseRootfsForChecks = autowrapLib.mkRootfs {
    pkgs = aarch64Base;
    guestPkgs = guestBase;
    name = "nixpkgs-fexwrapped-rootfs";
  };

  guestHello = guestBase.hello;
  wrappedHello = autowrapLib.mkPackage {
    pkgs = aarch64Base;
    hostSystem = "aarch64-linux";
    guestSystem = "x86_64-linux";
    backend = fexBackendAarch64;
    rootfs = baseRootfsForChecks;
    name = "hello";
    guest = guestHello;
    source = "check";
  };

  contractJson = builtins.toJSON {
    nativeCount = builtins.length routeAarch64ForChecks.inventory.native;
    nonNativeCount = builtins.length routeAarch64ForChecks.inventory.nonNative;
    customNames = routeAarch64ForChecks.selections.customNames;
    overrideNames = routeAarch64ForChecks.selections.overrideNames;
    autoCount = builtins.length routeAarch64ForChecks.selections.autoNames;
  };

  checks = {
    x86_64-linux = {
      identity = x86Pkgs.runCommand "nixpkgs-fexwrapped-x86-identity" { } ''
        mkdir -p "$out"
        echo "${x86Pkgs.stdenv.hostPlatform.system}" > "$out/system"
      '';
    };
    aarch64-linux = {
      contracts = aarch64Base.runCommand "nixpkgs-fexwrapped-aarch64-contracts" {
        passAsFile = [ "contractJson" ];
        inherit contractJson;
      } ''
        mkdir -p "$out"
        cp "$contractJsonPath" "$out/contracts.json"
      '';
      smoke = aarch64Base.runCommand "nixpkgs-fexwrapped-smoke" {
        nativeBuildInputs = [ wrappedHello ];
      } ''
        "${wrappedHello}/bin/hello" > "$out"
      '';
    };
  };
in
{
  inherit
    targets
    discoverModules
    mkBackend
    mkRoute
    overlay
    x86Pkgs
    aarch64Base
    aarch64Pkgs
    guestBase
    fexBackendAarch64
    checks;
  fexPackage = fexBackendAarch64.package;
  legacyPackages = {
    x86_64-linux = x86Pkgs;
    aarch64-linux = aarch64Pkgs;
  };
  inherit (nativeLib) mkInventory probeGuest probeHost;
  native = nativeLib;
  autowrap = autowrapLib;
  custom = customLib;
  customOverrides = overridesLib;
  libs = {
    native = nativeLib;
    autowrap = autowrapLib;
    custom = customLib;
    customOverrides = overridesLib;
  };
}
