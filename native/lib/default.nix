{ lib }:
let
  tryEval = builtins.tryEval;

  probeGuest = { guestPkgs, name }:
    let packageResult = tryEval guestPkgs.${name}; in
    if !packageResult.success then
      {
        kind = "guest-eval-error";
        inherit name;
        message = packageResult.value;
      }
    else if !(lib.isDerivation packageResult.value) then
      {
        kind = "not-derivation";
        inherit name;
      }
    else
      let package = packageResult.value;
          drvResult = tryEval package.drvPath;
      in
      if !drvResult.success then
        {
          kind = "guest-drv-error";
          inherit name;
          message = drvResult.value;
        }
      else
        let pnameResult = tryEval ((package.meta or { }).pname or null); in
        {
          kind = "candidate";
          inherit name;
          guestDrvPath = builtins.unsafeDiscardStringContext drvResult.value;
          pname = if pnameResult.success then pnameResult.value else null;
        };

  probeHost = { hostPkgs, name, platform, checkDrv ? true }:
    if !(builtins.hasAttr name hostPkgs) then
      {
        status = "non-native";
        reason = "missing";
      }
    else
      let
        packageResult = tryEval (
          let package = hostPkgs.${name}; in
          if !(lib.isDerivation package) then
            { status = "non-native"; reason = "not-derivation"; }
          else
            let
              available = lib.meta.availableOn platform package;
              broken = (package.meta or { }).broken or false;
            in
            if !available then
              { status = "non-native"; reason = "platform-unsupported"; }
            else if broken then
              { status = "non-native"; reason = "broken"; }
            else
              { status = "native"; reason = null; }
        );
      in
      if !packageResult.success then
        {
          status = "non-native";
          reason = "eval-error";
          message = packageResult.value;
        }
      else if packageResult.value.status != "native" || !checkDrv then
        packageResult.value
      else
        let drvResult = tryEval hostPkgs.${name}.drvPath; in
        if !drvResult.success then
          {
            status = "non-native";
            reason = "drv-error";
            message = drvResult.value;
          }
        else
          packageResult.value;

  liveInventory = {
    hostPkgs,
    guestPkgs,
    hostSystem,
    guestSystem,
    checkHostDrv ? true,
  }:
    let
      guestNames = builtins.attrNames guestPkgs;
      guestProbes = map (name: probeGuest { inherit guestPkgs name; }) guestNames;
      ignored = map (probe: probe.name) (builtins.filter (probe: probe.kind == "not-derivation") guestProbes);
      guestFailures = builtins.filter
        (probe: probe.kind == "guest-eval-error" || probe.kind == "guest-drv-error")
        guestProbes;
      candidates = builtins.filter (probe: probe.kind == "candidate") guestProbes;
      platform = hostPkgs.stdenv.hostPlatform;

      packages = builtins.listToAttrs (map (candidate:
        let
          host = probeHost {
            inherit hostPkgs platform;
            name = candidate.name;
            checkDrv = checkHostDrv;
          };
        in
        {
          name = candidate.name;
          value = {
            inherit (candidate) guestDrvPath pname;
            inherit host;
            native = host.status == "native";
          };
        }
      ) candidates);

      groups = builtins.foldl' (acc: name:
        let
          key = builtins.unsafeDiscardStringContext packages.${name}.guestDrvPath;
        in
        acc // {
          ${key} = (acc.${key} or [ ]) ++ [ name ];
        }
      ) { } (builtins.attrNames packages);

      groupList = map (key: groups.${key}) (builtins.attrNames groups);
      chooseCanonical = names:
        let matchingPname = builtins.filter
          (name: (packages.${name}.pname or null) == name)
          names;
        in
        if matchingPname != [ ] then
          builtins.head matchingPname
        else
          builtins.head (lib.sort (a: b: a < b) names);

      canonicalGroups = map (members: {
        canonical = chooseCanonical members;
        inherit members;
      }) groupList;

      aliasEntries = builtins.concatMap
        (group:
          map
            (member: {
              name = member;
              value = group.canonical;
            })
            (builtins.filter (member: member != group.canonical) group.members))
        canonicalGroups;
      aliases = builtins.listToAttrs aliasEntries;

      canonicalNames = map (group: group.canonical) canonicalGroups;
      sortNames = names: lib.sort (a: b: a < b) names;
      nativeNames = sortNames (builtins.filter (name: packages.${name}.native) canonicalNames);
      nonNativeNames = sortNames (builtins.filter (name: !(packages.${name}.native)) canonicalNames);
      toSet = names: builtins.listToAttrs (map (name: { name = name; value = true; }) names);
    in
    {
      inherit hostSystem guestSystem;
      inherit packages aliases ignored guestFailures;
      inherit nativeNames nonNativeNames;
      nativeSet = toSet nativeNames;
      nonNativeSet = toSet nonNativeNames;
      native = nativeNames;
      nonNative = nonNativeNames;
    };

in
{
  inherit probeGuest probeHost;

  mkInventory = {
    hostPkgs,
    guestPkgs,
    hostSystem,
    guestSystem,
    nixpkgsRev ? null,
    manifest ? null,
    checkHostDrv ? true,
  }:
    let manifestMatches =
      manifest != null
      && (manifest.nixpkgsRev or null) == nixpkgsRev
      && (manifest.hostSystem or null) == hostSystem
      && (manifest.guestSystem or null) == guestSystem;
    in
    if manifestMatches then
      manifest
    else
      liveInventory {
        inherit hostPkgs guestPkgs hostSystem guestSystem checkHostDrv;
      } // {
        inherit nixpkgsRev;
      };
}
