# nixpkgs-fexwrapped design draft

## Purpose

`nixpkgs-fexwrapped` provides a host-aware package set for running nixpkgs packages that only exist for x86 on aarch64 Linux through FEX.

The same NixOS or package configuration must work on both x86 and aarch64 without changes:

- On x86, packages come from native x86 nixpkgs.
- On aarch64, packages native to aarch64 come from native aarch64 nixpkgs.
- On aarch64, packages that only exist for x86 are replaced by FEX-wrapped x86 packages.
- On aarch64, explicit custom-overrides can replace a working aarch64 package for better functionality.

FEX runs x86 Linux executables on an aarch64 Linux host. A FEX-wrapped package keeps its complete x86 payload, including libraries. Only executable entry points are wrapped. Libraries are used by x86 processes inside the FEX environment and are never wrapped.

## Definitions

- `hostSystem`: the system where the result runs. Initial FEX target: `aarch64-linux`.
- `guestSystem`: the system of the wrapped package. Initial FEX target: `x86_64-linux`.
- `hostPkgs`: nixpkgs instantiated for `hostSystem`.
- `guestPkgs`: nixpkgs instantiated for `guestSystem`.
- Native aarch64 package: a host package that exists in `hostPkgs`, evaluates to a derivation, is available on the host platform, and is not marked broken.
- Non-native package: a guest package that has no usable native aarch64 package.
- Working aarch64 package: a native aarch64 package, a native replacement, or a FEX-wrapped x86 package that runs on aarch64.
- FEX-wrapped package: a host-system derivation containing an x86 package payload, a FEX runtime dependency, an x86 rootfs, and host wrappers for x86 executable entry points.

## Inputs

- `nixpkgs`: host and guest package sets, guest rootfs, and host build dependencies.
- `fex`: the FEX flake, pinned independently from the main nixpkgs input.
- `flake-parts`: flake output organization.
- `nix-wrapper-modules`: optional wrapper module helpers inside `custom/lib`.

The `fex` input does not follow the main `nixpkgs` input. Its own lock keeps its own nixpkgs dependency. Updates to nixpkgs change host packages, guest packages, and the rootfs. Updates to `fex` change the FEX interpreter and its host closure. The two update paths stay independent.

The FEX package is selected from the `fex` flake output, not from `hostPkgs.fex`. The backend takes a configurable FEX package attribute, such as the default package or a tuned FEX variant. A missing FEX output is an evaluation error naming the input and attribute. There is no fallback to `hostPkgs.fex`.

`flake-parts` and `nix-wrapper-modules` are library inputs and may follow the main nixpkgs input where they use nixpkgs library code.

No `flake-utils` input is required. Targets are explicit data. Optional development tools such as `nix-eval-jobs` and `nix-fast-build` stay outside the runtime input graph.

## Targets and routing

Target entries:

- `aarch64-linux`: host `aarch64-linux`, guest `x86_64-linux`, FEX backend.
- `x86_64-linux`: identity target. Packages come from native x86 nixpkgs. No FEX or custom-override layer is applied.

macOS is not a current target. No Darwin backend or macOS conditionals are included. The backend boundary remains available for another FEX package or execution environment later.

On the aarch64 target, routing order is:

1. A `custom-overrides` module exists: use its result.
2. Otherwise a `custom` module exists: use its result.
3. Otherwise a native aarch64 package exists in nixpkgs: use the nixpkgs package.
4. Otherwise the package is non-native and autowrap can wrap its executable entry points: use autowrap.
5. Otherwise the package is recorded as guest-only or requiring a module.

On the x86 target, every package comes from native x86 nixpkgs. FEX wrappers and custom-overrides do not apply.

The default overlay is host-aware and can be included unconditionally in the same configuration on both systems. On x86 it adds no FEX replacements. On aarch64 it performs the routing above.

## Flake outputs

- `lib`: shared inventory, selection, wrapper, backend, and package-set functions.
- `overlays.default`: host-aware routing overlay. Identity on x86. Routed on aarch64.
- `legacyPackages.x86_64-linux`: identity package set from native x86 nixpkgs.
- `legacyPackages.aarch64-linux`: routed aarch64 package set.
- `packages.<hostSystem>.fex`: selected FEX backend package for inspection.
- `checks.<hostSystem>`: inventory, contract, and wrapper checks.

The complete package set is exposed through `legacyPackages`, not through one monolithic package derivation.

## Repository layout

```text
flake.nix
lib/default.nix

native/
  default.nix
  lib/default.nix

custom/
  default.nix
  lib/default.nix
  <package>.nix
  <package>/default.nix

custom-overrides/
  default.nix
  lib/default.nix
  <package>.nix
  <package>/default.nix

autowrap/
  default.nix
  lib/default.nix
  backends/fex.nix
```

The root `lib` holds shared module discovery and selection plumbing.

Each folder has its own `lib` for backend Nix code used to author modules in that folder.

Module files are discovered from the filesystem. There is no central package list. A module may be `<package>.nix` or `<package>/default.nix`. Two definitions for the same package are an evaluation error.

The existing empty `native-overrides/` directory is renamed to `custom-overrides/`.

## Backend contract

The backend interface isolates emulator-specific behavior from inventory, routing, modules, and package-set construction.

A backend supplies:

- supported host and guest systems,
- the selected interpreter package and executable path,
- interpreter validation,
- rootfs construction,
- per-executable wrapper generation,
- guest environment rules,
- argv0 handling and its limits.

The FEX backend lives in `autowrap/backends/fex.nix`. It owns:

- selection from the `fex` flake input,
- interpreter path resolution and validation,
- FEX rootfs arguments and environment,
- wrapper invocation format,
- FEX-specific compatibility notes.

The rest of the flake does not reference the FEX flake directly.

## Native inventory

`native/default.nix` builds an inventory from `hostPkgs` and `guestPkgs`.

Package identity is an attribute path. Initial candidates are top-level derivations in `guestPkgs`. The schema supports deeper paths without changing nested package sets into top-level names.

A guest attribute is a candidate when it evaluates to a derivation. Non-package attributes, package sets, functions, and evaluation failures are excluded from candidates and recorded separately.

A candidate is native aarch64 when the host side satisfies all of:

1. The host attribute exists.
2. It evaluates to a derivation.
3. `lib.meta.availableOn hostPlatform` is true.
4. `meta.broken` is not true.
5. The derivation path evaluates successfully in exact probe mode.

The inventory records non-native reasons:

- absent from host package set,
- not a derivation on host,
- host evaluation failure,
- platform unsupported,
- marked broken,
- unavailable derivation path.

Inventory shape:

```text
{
  nixpkgsRev;
  hostSystem;
  guestSystem;
  packages;      # attr path -> probe record
  native;        # attr paths
  nonNative;     # attr paths with reasons
  aliases;       # alias attr path -> canonical attr path
  guestFailures; # guest candidates that failed evaluation
}
```

Alias detection groups guest attributes with the same derivation path. One canonical name is selected. Replacements for a canonical package also populate its known aliases. Modules use canonical names. A module keyed by an alias is reported.

Live inventory evaluation is authoritative. Enumeration forces a large part of nixpkgs. The inventory interface is kept separate from any generated manifest cache keyed by nixpkgs revision. A manifest is a cache, not a source of truth.

## Package layers

### autowrap

Autowrap is the default path when no native aarch64 package exists and generic FEX wrapping works.

It accepts a guest package and produces a host-system wrapper derivation. It does not execute guest binaries during its build.

It scans selected guest outputs for x86_64 ELF executables, initially under `bin`, `sbin`, and `libexec`. Detection uses host tools that inspect file headers, not guest execution.

For each executable entry point:

- the normal path becomes a host shell wrapper,
- the wrapper invokes the FEX interpreter on the guest executable,
- arguments are passed through,
- guest environment and rootfs settings come from the backend,
- host loader variables such as aarch64 `LD_LIBRARY_PATH` and `LD_PRELOAD` are not leaked into the guest environment.

The complete guest package payload is retained. Non-executable files and x86 libraries remain x86 and are exposed through the guest closure. Libraries are never wrapped.

Autowrap preserves guest outputs it can represent. Complex output layouts, packages with no x86 executable, packages requiring build-time guest execution, setuid or capability-dependent packages, and packages relying on argv0 behavior the backend cannot preserve are recorded with status and reason. They require `custom` when no working aarch64 package exists.

Library-only packages are recorded as guest-only. They are not inserted into the aarch64 package set as runnable wrappers. They remain guest dependencies of wrapped packages.

Wrapper metadata includes:

- guest package and guest system,
- backend name,
- wrapper status,
- wrapped executable paths,
- reason when no runnable wrapper exists.

Guest `passthru` is not copied wholesale. Only explicit wrapper metadata and module-provided passthru values are exposed.

### custom

`custom` is used when a working aarch64 package does not exist and autowrap does not work.

A custom module receives:

```text
{
  lib;
  pkgs;
  base;
  guestPkgs;
  guest;
  name;
  fex;
  helpers;
}
```

It returns one host-system derivation that runs on aarch64. It may use low-level wrapper, rootfs, and environment helpers from `custom/lib` or build a complete custom derivation.

A custom module targets a package classified non-native. If nixpkgs provides a working native aarch64 package, the module is an error. A replacement for that native package belongs in `custom-overrides`.

### custom-overrides

`custom-overrides` is the catch-all override layer for any package where a working aarch64 package exists but must be overridden for better functionality.

Cases include:

- overriding a native aarch64 nixpkgs package,
- supplying a native aarch64 package that nixpkgs does not provide,
- replacing a native aarch64 package with a better-running FEX-wrapped x86 package,
- overriding the x86 guest package before wrapping,
- overriding autowrap configuration for a non-native package,
- replacing an autowrap result with a more functional native or FEX-wrapped result.

A custom-override module receives access to:

```text
{
  lib;
  pkgs;
  base;
  prev;
  guestPkgs;
  native;      # host package when present
  guest;       # x86 package when present
  name;
  fex;
  helpers;
}
```

It returns one host-system derivation. The result may be native aarch64 or FEX-wrapped x86. `meta.fexwrapped` records which source was selected.

`custom-overrides/lib` provides helpers for:

- overriding a native package with `overrideAttrs` or `override`,
- replacing a package with another native derivation,
- overriding the x86 guest package,
- wrapping a guest package through FEX with custom configuration,
- configuring executables, argv0, environment, rootfs additions, and wrapper arguments,
- preserving metadata and recording the override source.

A custom-override module may target any package present in the host or guest inventory. A module targeting a name absent from both is an error because the package identity and x86 parity cannot be established.

A package with both a `custom` module and a `custom-overrides` module is an error.

## FEX runtime and closures

A FEX-wrapped package depends on:

- the FEX package selected from the `fex` input,
- the generated x86 rootfs,
- the complete x86 guest package closure,
- the host wrapper derivation.

Adding a FEX-wrapped package to a NixOS system, profile, or other runtime closure installs FEX and the rootfs as part of that closure. No separate global FEX enablement is needed for wrapped packages to run.

Native aarch64 results, including native custom-overrides, do not depend on FEX. Replacing a native aarch64 package with a FEX-wrapped x86 package does pull FEX and the rootfs into the closure.

Binfmt registration remains a separate host configuration concern. Direct wrapper execution does not need binfmt. Binfmt is needed when a host process outside a wrapper must execute an x86 ELF directly, or when the Nix daemon builds x86 derivations. The flake does not install binfmt registrations or change Nix settings.

## Rootfs

FEX requires an x86 rootfs on an aarch64 host. The FEX backend builds rootfs derivations from the main nixpkgs input's `guestPkgs`. It does not download an external rootfs.

The backend supports:

- a shared base rootfs built from guest glibc and base guest packages,
- a per-package closure rootfs for packages that expect libraries under rootfs paths.

The FEX interpreter and its host closure come from the `fex` input. The rootfs and guest packages come from the main `nixpkgs` input. The closures remain separate:

- FEX executable and host libraries: aarch64, from the `fex` input and its nixpkgs lock.
- Guest binaries, libraries, and rootfs: x86, from the main `nixpkgs` input.
- Wrapper derivations: aarch64, depending on both.

Rootfs selection is part of the wrapper configuration and can be overridden by custom-overrides or custom modules.

## Folder libs

| Folder | Lib responsibility |
|---|---|
| `native/lib` | Platform probes, derivation and availability checks, inventory construction, alias grouping, non-native extraction |
| `custom/lib` | FEX wrapper builders, rootfs selection, guest environment construction, executable helpers, optional `nix-wrapper-modules` integration |
| `custom-overrides/lib` | Native override and replacement helpers, guest override helpers, FEX wrapper override helpers, metadata helpers |
| `autowrap/lib` | ELF discovery, wrapper script generation, rootfs plumbing, output and metadata construction, backend contract, FEX backend |

`custom/lib` can use `nix-wrapper-modules` for wrappers that need env, flags, runtime packages, argv0, and wrapper variants. The underlying FEX invocation helpers come from `autowrap/lib`, so custom wrappers and autowrap share execution semantics. Packages with unusual layouts use the lower-level helpers directly.

## Validation and checks

Checks cover:

- inventory shape and deterministic alias selection,
- custom modules target non-native packages,
- custom-overrides targets exist in host or guest inventory,
- custom and custom-overrides sets are disjoint,
- autowrap candidates exclude custom and custom-overrides names,
- routed aarch64 package set follows the selection order,
- x86 package set remains an identity package set,
- wrapper metadata and executable maps are complete,
- wrapper generation for a small x86 fixture when the guest package is available,
- native and FEX-wrapped custom-override results record the correct source and closure behavior.

## Fixed constraints

- The entire FEX-wrapped package payload, including libraries, remains x86.
- Libraries are never wrapped. They are used only by x86 processes inside the FEX environment.
- x86 libraries cannot satisfy aarch64 linking or aarch64 build dependencies.
- Uncached x86 derivations require an x86 builder or FEX binfmt available to the Nix daemon and sandbox. Wrappers do not make x86 builds possible.
- Direct wrapper execution does not require binfmt. Binfmt is required for direct execution outside wrappers and for x86 builds.
- Graphics thunks, hardware acceleration, setuid helpers, services, and packages requiring guest execution during build belong in custom modules or custom-overrides as appropriate.
- FEX is an aarch64 Linux emulator. macOS is not a target in this plan. Other host systems require another backend.
- Nix enumeration can be expensive. The inventory interface remains independent of any generated manifest cache.
- There is no silent fallback from the `fex` input to `hostPkgs.fex`.
- There is no silent fallback when a module target is missing, duplicated, or assigned to the wrong layer.

## Implementation sequence

1. Create flake structure with `flake-parts`, the `nixpkgs` and `fex` inputs, target entries, and output descriptions.
2. Implement `native/lib` probes, inventory, alias grouping, and status records.
3. Implement `autowrap/lib` backend contract, FEX backend, rootfs builders, ELF discovery, and wrapper generation.
4. Implement `custom-overrides` discovery, helpers, native override path, guest override path, and FEX-wrapped override path.
5. Implement `custom` discovery, modules, and full custom wrapper helpers.
6. Implement layer selection and the host-aware overlay, including x86 identity routing and aarch64 selection order.
7. Implement `legacyPackages` for x86 and aarch64, wrapper metadata, and FEX closure behavior.
8. Add checks for inventory, module contracts, routing, alias handling, and wrapper generation.
9. Rename `native-overrides/` to `custom-overrides/` and document module authoring with examples.
