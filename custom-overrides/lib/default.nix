{ lib, autowrapLib }:
let
  annotateNative = drv:
    autowrapLib.annotate {
      inherit drv;
      source = "custom-override";
      details = {
        resultKind = "native";
      };
    };
in
rec {
  inherit (autowrapLib) annotate mkRootfs mkWrapper mkWrapperScript;

  annotateSource = { drv, source ? "custom-override", details ? { } }:
    autowrapLib.annotate { inherit drv source details; };

  overrideNativeAttrs = drv: f:
    if drv ? overrideAttrs then
      annotateNative (drv.overrideAttrs f)
    else
      throw "nixpkgs-fexwrapped: package has no overrideAttrs";

  overrideNative = drv: args:
    if drv ? override then
      annotateNative (drv.override args)
    else
      throw "nixpkgs-fexwrapped: package has no override";

  replaceNative = drv: annotateNative drv;

  wrapNative = { pkgs, drv, program ? null, name ? null, env ? { } }:
    let
      programName =
        if program != null then program
        else if ((drv.meta or { }).mainProgram or null) != null then (drv.meta or { }).mainProgram
        else throw "nixpkgs-fexwrapped: wrapNative requires program or meta.mainProgram";
      wrapperName =
        if name != null then name else "${drv.name or "native"}-wrapped";
      envArgs = lib.concatMapStringsSep " " (envName:
        "--set ${envName} ${lib.escapeShellArg (toString env.${envName})}"
      ) (builtins.attrNames env);
      wrapped = pkgs.symlinkJoin {
        name = wrapperName;
        paths = [ drv ];
        nativeBuildInputs = [ pkgs.makeWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/${programName}" ${envArgs}
        '';
      };
    in
    annotateNative wrapped;

  overrideGuestAttrs = guest: f:
    if guest ? overrideAttrs then
      guest.overrideAttrs f
    else
      throw "nixpkgs-fexwrapped: guest package has no overrideAttrs";

  overrideGuest = guest: args:
    if guest ? override then
      guest.override args
    else
      throw "nixpkgs-fexwrapped: guest package has no override";

  overrideGuestPackage = { guest, override ? { }, overrideAttrs ? null }:
    let base = if override != { } then overrideGuest guest override else guest;
    in
    if overrideAttrs != null then overrideGuestAttrs base overrideAttrs else base;

  mkPackage = args:
    autowrapLib.mkPackage (args // {
      source = args.source or "custom-override";
      meta = (args.meta or { }) // {
        fexwrapped = ((args.meta or { }).fexwrapped or { }) // {
          resultKind = "fex";
        };
      };
    });

  mkFexWrapped = mkPackage;
  mkWrappedOverride = mkPackage;
}
