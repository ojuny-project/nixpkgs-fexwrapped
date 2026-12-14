{ lib }:
let
  wrapperParts = { pkgs, backend, rootfs, env ? { }, argv0 ? null, args ? [ ] }:
    let
      allEnv = (backend.env rootfs) // env;
      envLines = lib.concatMapStringsSep "\n" (envName:
        "printf '%s\\n' " + lib.escapeShellArg (
          "export " + envName + "=" + lib.escapeShellArg (toString allEnv.${envName})
        )
      ) (builtins.attrNames allEnv);
      argv0Part =
        if argv0 == null then ""
        else if backend.supportsArgv0 or false then " --argv0 " + lib.escapeShellArg (toString argv0)
        else throw "nixpkgs-fexwrapped: backend ${backend.name} does not support argv0";
      invocationText =
        lib.escapeShellArg backend.interpreter
        + argv0Part
        + lib.concatMapStrings (arg: " " + lib.escapeShellArg (toString arg)) args;
    in
    {
      inherit allEnv envLines invocationText;
      emitWrapper = ''
        emit_wrapper() {
          local guest_path="$1"
          local dest_path="$2"
          mkdir -p "$(dirname "$dest_path")"
          {
            printf '%s\n' '#!${pkgs.runtimeShell}'
            printf '%s\n' 'unset LD_LIBRARY_PATH LD_PRELOAD'
            ${envLines}
            printf 'exec %s %s "$@"\n' ${lib.escapeShellArg invocationText} "$guest_path"
          } > "$dest_path"
          chmod +x "$dest_path"
          printf '%s\n' "$guest_path" >> "$NIX_BUILD_TOP/wrapped-executables"
        }
      '';
    };

in
rec {
  mkWrapperScript = { pkgs, backend, rootfs, guestExe, env ? { }, argv0 ? null, args ? [ ] }:
    let parts = wrapperParts { inherit pkgs backend rootfs env argv0 args; };
    in ''
      #!${pkgs.runtimeShell}
      unset LD_LIBRARY_PATH LD_PRELOAD
      ${lib.concatMapStringsSep "\n" (envName:
        "export ${envName}=${lib.escapeShellArg (toString parts.allEnv.${envName})}"
      ) (builtins.attrNames parts.allEnv)}
      exec ${parts.invocationText} ${lib.escapeShellArg (toString guestExe)} "$@"
    '';

  mkWrapper = { pkgs, backend, rootfs, guestExe, name ? "fexwrapped", env ? { }, argv0 ? null, args ? [ ] }:
    pkgs.writeShellScriptBin name (mkWrapperScript { inherit pkgs backend rootfs guestExe env argv0 args; });

  mkRootfs = { pkgs, guestPkgs, name ? "nixpkgs-fexwrapped-rootfs", packages ? [ ] }:
    let
      linkLibs = package:
        "if [ -d " + lib.escapeShellArg "${package}/lib" + " ]; then\n"
        + "  for f in " + lib.escapeShellArg "${package}/lib" + "/*; do\n"
        + "    if [ -e \"$f\" ] || [ -L \"$f\" ]; then\n"
        + "      ln -sf \"$f\" \"$out/lib/$(basename \"$f\")\"\n"
        + "    fi\n"
        + "  done\n"
        + "fi\n";
      packageLinks = lib.concatStringsSep "\n" (map linkLibs packages);
    in
    pkgs.runCommand name { } ''
      mkdir -p "$out/lib" "$out/lib64" "$out/usr"
      ${linkLibs guestPkgs.glibc}
      if [ -e "$out/lib/ld-linux-x86-64.so.2" ]; then
        ln -sf "$out/lib/ld-linux-x86-64.so.2" "$out/lib64/ld-linux-x86-64.so.2"
      fi
      ln -sfn "$out/lib" "$out/usr/lib"
      ${packageLinks}
    '';

  annotate = { drv, source ? "autowrap", details ? { } }:
    let
      oldMeta = drv.meta or { };
      oldPassthru = drv.passthru or { };
      fexMeta = (oldMeta.fexwrapped or { }) // { inherit source; } // details;
      newMeta = oldMeta // { fexwrapped = fexMeta; };
      newPassthru = oldPassthru // {
        fexwrapped = (oldPassthru.fexwrapped or { }) // fexMeta;
      };
    in
    if drv ? overrideAttrs then
      drv.overrideAttrs (old: {
        meta = (old.meta or { }) // {
          fexwrapped = ((old.meta or { }).fexwrapped or { }) // fexMeta;
        };
        passthru = (old.passthru or { }) // {
          fexwrapped = ((old.passthru or { }).fexwrapped or { }) // fexMeta;
        };
      })
    else
      drv // {
        meta = newMeta;
        passthru = newPassthru;
      };

  mkPackage = {
    pkgs,
    hostSystem,
    guestSystem,
    backend,
    rootfs,
    name,
    guest,
    source ? "autowrap",
    status ? "wrapped",
    reason ? null,
    env ? { },
    argv0 ? null,
    args ? [ ],
    meta ? { },
    passthru ? { },
  }:
    if !(builtins.elem hostSystem (backend.supportedHostSystems or [ ])) then
      throw "nixpkgs-fexwrapped: backend ${backend.name} does not support host system ${hostSystem}"
    else if !(builtins.elem guestSystem (backend.supportedGuestSystems or [ ])) then
      throw "nixpkgs-fexwrapped: backend ${backend.name} does not support guest system ${guestSystem}"
    else
      let
        outputs = guest.outputs or [ "out" ];
        parts = wrapperParts { inherit pkgs backend rootfs env argv0 args; };
        outputCommands = lib.concatMapStrings (output:
          "mirror_output "
          + lib.escapeShellArg "${guest.${output}}"
          + " \"$" + output + "\"\n"
        ) outputs;
        mirrorOutput = ''
          is_wrappable() {
            local rel="$1"
            local path="$2"
            case "$rel" in
              bin/*|sbin/*|libexec/*) ;;
              *) return 1 ;;
            esac
            if [ ! -e "$path" ]; then
              return 1
            fi
            local desc
            desc="$(file -bL "$path")"
            case "$desc" in
              *ELF\ 64-bit*) ;;
              *) return 1 ;;
            esac
            case "$desc" in
              *x86-64*) ;;
              *) return 1 ;;
            esac
            case "$desc" in
              *executable*) return 0 ;;
              *) return 1 ;;
            esac
          }

          mirror_output() {
            local src="$1"
            local dest="$2"
            mkdir -p "$dest"
            (
              cd "$src"
              find . -mindepth 1 -print0 | while IFS= read -r -d "" path; do
                rel="''${path#./}"
                src_path="$src/$rel"
                dest_path="$dest/$rel"
                if [ -L "$src_path" ]; then
                  if [ -e "$src_path" ] && is_wrappable "$rel" "$src_path"; then
                    emit_wrapper "$src_path" "$dest_path"
                  else
                    mkdir -p "$(dirname "$dest_path")"
                    ln -s "$src_path" "$dest_path"
                  fi
                elif [ -d "$src_path" ]; then
                  mkdir -p "$dest_path"
                elif [ -f "$src_path" ]; then
                  if is_wrappable "$rel" "$src_path"; then
                    emit_wrapper "$src_path" "$dest_path"
                  else
                    mkdir -p "$(dirname "$dest_path")"
                    ln -s "$src_path" "$dest_path"
                  fi
                fi
              done
            )
          }
        '';
        fexwrappedMeta = {
          guestName = name;
          guestSystem = guestSystem;
          backend = backend.name;
          source = source;
          inherit status reason;
        } // (meta.fexwrapped or { });
      in
      pkgs.stdenvNoCC.mkDerivation {
        pname = "${name}-fexwrapped";
        version = guest.version or "0";
        inherit outputs;
        dontUnpack = true;
        dontConfigure = true;
        dontBuild = true;
        dontFixup = true;
        nativeBuildInputs = [ pkgs.file pkgs.findutils ];
        buildCommand = ''
          set -euo pipefail
          : > "$NIX_BUILD_TOP/wrapped-executables"
          if [ ! -x ${lib.escapeShellArg backend.interpreter} ]; then
            echo ${lib.escapeShellArg "nixpkgs-fexwrapped: interpreter not found: ${backend.interpreter}"} >&2
            exit 1
          fi
          ${parts.emitWrapper}
          ${mirrorOutput}
          ${outputCommands}
          if [ -n "''${out:-}" ]; then
            mkdir -p "$out/share/nixpkgs-fexwrapped"
            cp "$NIX_BUILD_TOP/wrapped-executables" "$out/share/nixpkgs-fexwrapped/wrapped-executables"
            if [ -s "$NIX_BUILD_TOP/wrapped-executables" ]; then
              printf '%s\n' "wrapped" > "$out/share/nixpkgs-fexwrapped/status"
            else
              printf '%s\n' "no-x86-executables" > "$out/share/nixpkgs-fexwrapped/status"
            fi
          fi
        '';
        meta = (guest.meta or { }) // meta // {
          platforms = [ hostSystem ];
          broken = false;
          fexwrapped = fexwrappedMeta;
        };
        passthru = passthru // {
          guestPackage = guest;
          fexPackage = backend.package;
          fexRootfs = rootfs;
          fexBackend = backend;
          fexwrapped = fexwrappedMeta;
        };
      };
}
