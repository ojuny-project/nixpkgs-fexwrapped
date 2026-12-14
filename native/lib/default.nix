{ lib }:
let
  tryEval = builtins.tryEval;

  probeGuest = { guestPkgs, guestPlatform ? guestPkgs.stdenv.hostPlatform, name, checkDrv ? false }:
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
      let
        package = packageResult.value;
        guestCheck = tryEval (
          if !(lib.meta.availableOn guestPlatform package) then
            {
              kind = "guest-unavailable";
              reason = "platform-unsupported";
            }
          else if (package.meta or { }).broken or false then
            {
              kind = "guest-unavailable";
              reason = "broken";
            }
          else
            {
              kind = "guest-available";
            }
        );
      in
      if !guestCheck.success then
        {
          kind = "guest-eval-error";
          inherit name;
          message = guestCheck.value;
        }
      else if guestCheck.value.kind == "guest-unavailable" then
        guestCheck.value // { inherit name; }
      else
        let
          drvResult =
            if checkDrv then tryEval package.drvPath
            else { success = true; value = null; };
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
            guestDrvPath =
              if checkDrv then builtins.unsafeDiscardStringContext drvResult.value else null;
            pname = if pnameResult.success then pnameResult.value else null;
          };

  probeHost = { hostPkgs, name, platform, checkDrv ? false }:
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
    checkHostDrv ? false,
    checkGuestDrv ? false,
  }:
    let
      guestNames = builtins.attrNames guestPkgs;
      guestProbes = map (name: probeGuest {
        inherit guestPkgs name;
        checkDrv = checkGuestDrv;
      }) guestNames;
      ignored = map (probe: probe.name) (builtins.filter (probe: probe.kind == "not-derivation") guestProbes);
      guestUnavailable = builtins.filter (probe: probe.kind == "guest-unavailable") guestProbes;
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

      groups =
        if checkGuestDrv then
          builtins.foldl' (acc: name:
            let
              key = builtins.unsafeDiscardStringContext packages.${name}.guestDrvPath;
            in
            acc // {
              ${key} = (acc.${key} or [ ]) ++ [ name ];
            }
          ) { } (builtins.attrNames packages)
        else
          { };

      groupList =
        if checkGuestDrv then
          map (key: groups.${key}) (builtins.attrNames groups)
        else
          map (name: [ name ]) (builtins.attrNames packages);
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

      aliasEntries =
        if checkGuestDrv then
          builtins.concatMap
            (group:
              map
                (member: {
                  name = member;
                  value = group.canonical;
                })
                (builtins.filter (member: member != group.canonical) group.members))
            canonicalGroups
        else
          [ ];
      aliases = builtins.listToAttrs aliasEntries;

      canonicalNames = map (group: group.canonical) canonicalGroups;
      sortNames = names: lib.sort (a: b: a < b) names;
      nativeNames = sortNames (builtins.filter (name: packages.${name}.native) canonicalNames);
      nonNativeNames = sortNames (builtins.filter (name: !(packages.${name}.native)) canonicalNames);
      toSet = names: builtins.listToAttrs (map (name: { name = name; value = true; }) names);
    in
    {
      inherit hostSystem guestSystem;
      inherit packages aliases ignored guestUnavailable guestFailures;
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
    checkHostDrv ? false,
    checkGuestDrv ? false,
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
        inherit hostPkgs guestPkgs hostSystem guestSystem checkHostDrv checkGuestDrv;
      } // {
        inherit nixpkgsRev;
      };
}
