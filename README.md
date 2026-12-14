# nixpkgs-fexwrapped

FEX-wrapped nixpkgs packages for aarch64 Linux.

The flake keeps one configuration working on both x86 and aarch64:

- On `x86_64-linux`, packages come from native x86 nixpkgs.
- On `aarch64-linux`, packages native to aarch64 come from nixpkgs.
- On `aarch64-linux`, x86-only packages are replaced by FEX-wrapped x86 packages.
- On `aarch64-linux`, `custom-overrides` can replace any working aarch64 package for better functionality.

A FEX-wrapped package keeps its complete x86 payload, including x86 libraries. Only executable entry points are wrapped. Libraries are never wrapped and are used by x86 processes inside the FEX environment.

## Inputs

- `nixpkgs`: host and guest package sets and generated guest rootfs.
- `fex`: independent FEX flake input with its own nixpkgs lock.
- `flake-parts`: flake output organization.
- `nix-wrapper-modules`: optional wrapper-module helpers.

The FEX input uses `git+https://github.com/FEX-Emu/FEX?submodules=1` because the `github` input scheme does not support the submodules declared by the FEX flake. The FEX input does not follow the main nixpkgs input, so FEX and nixpkgs update independently.

## Outputs

- `lib`: inventory, selection, module, backend, overlay, and package-set functions.
- `overlays.default`: host-aware routing overlay. Identity on x86; routed on aarch64.
- `legacyPackages.x86_64-linux`: native x86 package set.
- `legacyPackages.aarch64-linux`: routed aarch64 package set.
- `packages.aarch64-linux.fex`: selected FEX package from the FEX input.
- `checks.<system>`: evaluation and smoke checks.

## Usage

Include the overlay unconditionally in a configuration that runs on both x86 and aarch64:

```nix
{
  inputs.nixpkgs-fexwrapped.url = "github:example/nixpkgs-fexwrapped";

  # In a NixOS module or package set:
  # nixpkgs.overlays = [ inputs.nixpkgs-fexwrapped.overlays.default ];
}
```

On `x86_64-linux`, the overlay returns no replacements.

On `aarch64-linux`, accessing a routed package selects the result by this order:

1. `custom-overrides` module, if one exists.
2. `custom` module, if one exists.
3. Native aarch64 package from nixpkgs, if available.
4. Autowrap FEX package for a non-native runnable package.
5. Guest-only package, not wrapped.

The package set can also be used directly through `legacyPackages.aarch64-linux`.

## Layers

- `native`: enumerates guest packages, probes native aarch64 availability, records reasons, and optionally groups aliases by guest derivation path.
- `autowrap`: default generic FEX wrapping for packages with no native aarch64 build.
- `custom`: full custom FEX wrapper for packages where no working aarch64 package exists and autowrap does not work.
- `custom-overrides`: catch-all override for any package where a working aarch64 package exists but needs replacement or configuration for better functionality.

`custom-overrides` can:

- modify a native aarch64 package,
- supply a native aarch64 package that nixpkgs does not provide,
- replace a native aarch64 package with a FEX-wrapped x86 package,
- override the x86 guest package before wrapping,
- override autowrap configuration for a non-native package.

A package with both `custom` and `custom-overrides` is an error. A `custom` module targeting a native aarch64 package is an error.

## Module files

Modules are files in `custom/` and `custom-overrides/`. Both forms are accepted:

```text
custom/<package>.nix
custom/<package>/default.nix
custom-overrides/<package>.nix
custom-overrides/<package>/default.nix
```

Module names are exact nixpkgs package attribute names. Alias names are rejected. Duplicate definitions are rejected. There is no central package list.

### `custom` module

```nix
{
  pkgs,
  hostSystem,
  guestSystem,
  guest,
  name,
  fex,
  rootfs,
  helpers,
  ...
}:
helpers.mkPackage {
  inherit pkgs hostSystem guestSystem rootfs name guest;
  backend = fex;
  env = {
    EXAMPLE_FLAG = "1";
  };
}
```

`helpers` is `custom/lib`. It exposes `mkPackage`, `mkFexPackage`, `mkWrapper`, `mkWrapperScript`, `mkRootfs`, `annotate`, and optional `nix-wrapper-modules` helpers:

- `wrapperLib`
- `wrapperModules`
- `evalWrapperModule`
- `evalWrapperConfig`

Use `mkWrapper` and `mkRootfs` for packages that need a fully custom derivation.

### `custom-overrides` module

Native override:

```nix
{ native, helpers, ... }:
helpers.overrideNativeAttrs native (old: {
  patches = (old.patches or [ ]) ++ [ ./my-fix.patch ];
});
```

Replace a native package with a FEX-wrapped x86 package:

```nix
{
  pkgs,
  hostSystem,
  guestSystem,
  guest,
  name,
  fex,
  rootfs,
  helpers,
  ...
}:
helpers.mkPackage {
  inherit pkgs hostSystem guestSystem rootfs name guest;
  backend = fex;
  env = {
    EXAMPLE_MODE = "compat";
  };
}
```

Override the guest x86 package before wrapping:

```nix
{
  pkgs,
  hostSystem,
  guestSystem,
  guest,
  name,
  fex,
  rootfs,
  helpers,
  ...
}:
helpers.mkPackage {
  inherit pkgs hostSystem guestSystem rootfs name;
  backend = fex;
  guest = helpers.overrideGuestAttrs guest (old: {
    patches = (old.patches or [ ]) ++ [ ./fex-compat.patch ];
  });
}
```

`custom-overrides/lib` exposes `overrideNativeAttrs`, `overrideNative`, `replaceNative`, `wrapNative`, `overrideGuestAttrs`, `overrideGuest`, `overrideGuestPackage`, `mkPackage`, `mkFexWrapped`, `mkWrappedOverride`, `mkWrapper`, `mkWrapperScript`, `mkRootfs`, `annotate`, and `annotateSource`.

## FEX runtime and rootfs

A FEX-wrapped package depends on the selected FEX package and a generated x86 rootfs. Adding a wrapped package to a NixOS system, profile, or other runtime closure pulls FEX and the rootfs into that closure. Native results do not depend on FEX.

Each wrapper output records wrapped entry points in `share/nixpkgs-fexwrapped/wrapped-executables` and a build-time status in `share/nixpkgs-fexwrapped/status`. A package with no x86 executable is marked `no-x86-executables`. Module-provided `status` and `reason` values are also stored in `meta.fexwrapped`.

The FEX backend selects `fex.packages.aarch64-linux.<packageAttr>` from the FEX input. The default `packageAttr` is `default`. A tuned FEX output can be selected in the target backend options in `lib/default.nix`. Missing FEX outputs are evaluation errors; there is no fallback to `hostPkgs.fex`.

The rootfs is built from the main nixpkgs input's `guestPkgs`. It does not download an external rootfs.

Direct wrapper execution does not require binfmt. Binfmt is needed when a process outside a wrapper executes an x86 ELF directly, or when the Nix daemon builds x86 derivations. This flake does not register binfmt entries or change Nix settings.

## Fixed limits

- The entire FEX-wrapped package payload, including libraries, stays x86.
- x86 libraries cannot satisfy aarch64 linking or build dependencies.
- Uncached x86 derivations require an x86 builder or FEX binfmt available to the Nix daemon and sandbox.
- Complex output layouts, build-time guest execution, setuid helpers, services, graphics thunks, and argv0-sensitive packages belong in `custom` or `custom-overrides`.
- The current targets are `x86_64-linux` identity routing and `aarch64-linux` FEX routing. macOS is not a target.
- Alias grouping by guest derivation path is opt-in through `checkGuestDrv` because forcing derivation paths for all guest packages is expensive. Without it, all attribute names are kept as separate packages.

## Development

Useful checks:

```sh
nix flake check --no-build
nix flake check --all-systems --no-build
nix eval .#checks.aarch64-linux.contracts.contractJson --raw
nix eval .#legacyPackages.aarch64-linux.<x86-only-package>.name
```

Inventory probing covers both package sets and is evaluation-heavy. A manifest cache can be supplied through the `manifest` option of `mkRoute` and `mkInventory`, keyed by nixpkgs revision, host system, and guest system.
