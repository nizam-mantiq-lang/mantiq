# Changelog

All notable changes to the Nizam/Mantiq compiler are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/); versions
are tagged (`v*`) and built by the release workflow (tag stamps
`src/version.nz`, builds the toolchain, packages deb/rpm/archlinux, and
publishes the GitHub Release + apt repo).

## [0.3.5] — 2026-12-28

The dict-correctness release from the PyThra port (nizam-mantiq-lang/
pythra-mantiq, `mtq/` slice) — chain-gated 55/55 (new dict regression
file).

### Fixed

- **`Dict[str, X]` key/value sizing** (#18): the `str` alias and the
  `*Str` variants were missing from the dict name tables — dicts were
  created with 8-byte keys, no string flag, and 8-byte value slots,
  corrupting the table on any real store. `dict_key_size_from_name`,
  `dict_key_llvm_from_name`, and `type_llvm_byte_size` now treat the
  string-family aliases like `String` (24-byte `{ ptr, len, cap }`
  storage on 64-bit).
- **`Any`-valued dict literals box** (#18): literal items with a
  declared `Any` value type stored aggregates raw into the fat slot —
  invalid IR (`store { ptr, i64, i64 }` into `{ ptr, ptr }`), clang
  rejected the module. Values now box via `emit_box_to_any` (the
  VarDecl convention: data box + RTTI), with string literals
  materialized owned first; slot size is the 16-byte fat value on both
  the write and read sides.

## [0.3.4] — 2026-12-27

The Mantiq-OOP completion release: inherited method calls from the PyThra
port (nizam-mantiq-lang/pythra-mantiq, `mtq/` slice) — chain-gated 54/54.

### Fixed

- **Inherited method calls** (#17): member calls mangled against the
  receiver's STATIC type (`Derived_greet`) were emitted even when the
  method was defined only on a base — the link failed with "use of
  undefined value". The call target now falls back through the
  `__base_` chain when the static mangled name was never emitted; own
  methods win (the walk runs only on a miss), so overrides dispatch to
  the derived definition, and multi-level chains walk transitively.
  Regression section 10 (runtime): one-level, two-level, override-wins.

## [0.3.3] — 2026-12-27

The Mantiq-OOP release: constructor semantics and inherited-class fixes
from the PyThra GUI toolkit port (nizam-mantiq-lang/pythra-mantiq, `mtq/`
slice) — each chain-gated 54/54 on both boxes.

### Fixed

- **`__init__` now runs at construction** (#15): ctors registered
  `__init__` for structs only and never invoked parameterized ones —
  Python-style class bodies were dead code. Classes register `__init__`
  signatures at decl emission; when a ctor supplies exactly one arg per
  param it is invoked with the instance slot after field init, byval
  aggregate params following the ptr-ified define ABI (spill + pass
  pointer), and the mutated struct reloaded. `super().__init__(kwargs)`
  chains now run end-to-end.
- **super() call-arg ABI**: super call sites typed args from raw
  inference — List/Key/str args went out as i64 or by-value structs
  against the byval-ified params (invalid IR). They now unwrap kwargs,
  read logical param types from the signature registries, convert string
  literals to owned strings, and spill byval aggregates.
- **Inherited class field indices** (#16): `emit_class_fields` counted
  raw commas in the base's `__all_fields_` string — aggregate type
  strings carry commas inside braces, shifting every own-field index of
  the derived class (Container.padding registered 13 vs emitted 7 →
  invalid GEPs). Top-level commas only now, with a brace-depth guard.
- **Unmatched ctor kwargs**: previously fell back to positional
  insertion, landing in unrelated fields with disagreeing types
  (`children` → `key`). They now skip the field chain (the value still
  reaches `__init__`), after walking the `__base_` chain — inherited
  fields register under the BASE name (`Car(wheels=...)` →
  `Vehicle.wheels`).

## [0.3.2] — 2026-12-27

The Mantiq-mode bug-fix release: five OOP/codegen fixes from the PyThra GUI
toolkit porting effort (nizam-mantiq-lang/pythra-mantiq), each with a minimal
repro, plus a new gated regression suite
(`test_mantiq_oop_regressions.mq` — the suite gate is now 54 tests).

### Fixed

- **Chained constructor calls** (#6): `Cls().method()` typed the ctor
  temporary as the Any box (the Identifier typecheck covered Struct but not
  Class), so method calls on ctor results emitted invalid IR. Class
  identifiers at call sites now resolve to declared instance types.
- **Undeclared self fields** (#7): `(deref self).name = v` without a
  declared `var name` compiled through the heuristic String-handle default
  (invalid IR for non-String values). Self-member assignments now validate
  against declared fields across the base chain (E0315 + guidance).
  Implicit field creation (Python parity) tracked as #13.
- **Dict/set without the import** (#8): dict literals and Dict/Set ctors
  emit `__mantiq_dict_*` runtime calls whose bodies live in
  std/collections.nz — without the import the program failed at LINK with
  "undefined symbol". Now E0315 with the import guidance.
- **`cls` member access** (#10): `@classmethod` parses but has no
  class-level storage; `cls.attr` reads AND writes fell through to the
  Any-box + Node/String heuristics (invalid IR). Now E0315 with guidance
  (instance fields / module-level globals); class-attribute defaults
  (`= ref F()`) remain supported. Real class-level storage tracked as #14.
- **Collection receivers on deref'd value locals** (#11):
  `(deref l).append(...)` on a value-typed List passed the struct by value
  where the runtime expects the storage slot address. List/Tuple/Dict
  receivers now take the byval slot address like the other aggregate kinds;
  the plain Pythonic forms (`l.append` on `let mut` locals) are unaffected.

## [0.3.1] — 2026-12-27

The bug-fix release: five correctness fixes found while hand-porting the
PyThra GUI toolkit to Mantiq (nizam-mantiq-lang/pythra-mantiq) — each with
a minimal repro, all gated by the 53-test suite on the `.175` box.

### Fixed

- **Stdlib resolution** (#1): the distribution fallback probed only
  `NIZAM_STD_PATH` or `compiler_lib_dir()`, so a stale user-local install
  in `~/.local/lib/mantiq` silently shadowed the packaged stdlib
  (duplicate struct declarations against a newer compiler). Candidate
  roots are now tried in priority order in two passes: `NIZAM_STD_PATH` >
  `compiler_lib_dir()` > `~/.local/lib/mantiq` > `/usr/local/lib/mantiq` >
  `/usr/lib/mantiq`; pass 1 requires `<root>/std/VERSION` to match the
  compiler version (marker-less stale installs are skipped), pass 2 is the
  legacy behavior. `std/VERSION` ships in the packages and is stamped by
  the release workflow.
- **Stack limit** (#2): compiling any std-importing program segfaulted
  silently on the default 8 MB stack (deep frontend recursion). The
  compiler now raises its stack soft limit to the hard limit at startup.
- **Chained member access** (#3): `(deref f).root.build_kind` GEP'd the
  struct field offset off the ADDRESS of the pointer slot instead of the
  stored value — reads returned adjacent-memory garbage and writes
  corrupted it. The member-lvalue path now loads the pointer value first
  when the object is a pointer-typed member expression.
- **cstr dict keys** (#4): a cstr key expression on a String-keyed dict
  (`d.has("k" to cstr)`) hashed the alloca slot (24 bytes of stack
  starting at an 8-byte pointer) while the insert path hashed the String
  struct — lookups silently never matched. Cstr keys are now converted to
  the `{ptr, len, cap}` storage form via `strlen` at both key sites.
- **Global String field indexing** (#5): `V.data[i]` on an imported
  global String emitted `getelementptr i8` + `load ptr` (invalid IR).
  The index load type is now resolved after the address emission — the
  point where the collection's inferred type is set.

## [0.3.0] — 2026-12-12

The compiler-speed release: development builds 2.5× faster out of the
box, opt-in per-module compilation with a parallel backend and a warm
object cache, and the faster system-clang backend — plus the JIT/REPL
signature cache and a batch of string/dict/field-access IR fixes.

### Added — build pipeline

- `--per-module`: one `.ll` per loaded module with cross-module
  stub-declares, per-unit object compiles, one final link. Cross-unit
  correctness is handled explicitly: drop glue is defined in exactly
  one unit (declares elsewhere), runtime glue skips functions the
  program itself defines (std.mem's allocator), module-level String
  globals NUL-terminate at their truncation point, and local
  initializers are emitted in every unit.
- Parallel per-unit backend compiles behind `--per-module`: a bounded
  fork/exec pool (width `min(nproc, 4)`, capped by
  `MemAvailable/300MB`, overridable with `NIZAM_PM_JOBS`), big-units-
  first scheduling, units reaped via `waitpid(-1)`. Release
  self-compile 96s → 44s on 2 cores.
- Per-unit object cache: content-hash `.o` reuse under
  `.mantiq_cache/pmobj/` (key pins the compiler generation + opt mode).
  Warm rebuilds reuse every unchanged unit with a byte-identical
  output binary; `--no-cache` bypasses entirely.
- Batch builds write `modsig_<hash>.sig` module interface texts
  (skip-if-exists) — the foundation for incremental lower/sema skip.

### Changed — build modes

- `nizam build` now defaults to `clang -O0` for development speed
  (self-compile 109s → 44s, 2.5×). `--release` restores `-O2`/`-Oz`;
  `--debug` is unchanged (`-O0 -g`). Release chain scripts are pinned
  to `--release`, so release artifacts are unaffected.
- System `clang` is preferred over `zig cc` in native backends
  (~3× faster invocation startup, measured 44.1s vs 47.8s on the
  release per-module self-compile) — gated on clang ≥ 15, since older
  clang rejects opaque-pointer IR (ubuntu-22.04's stock clang is 14);
  `zig cc` and `gcc` remain as fallbacks; wasm32-wasi and
  aarch64-freestanding links still use zig.

### Added — JIT / REPL

- Symbol-level signature cache for REPL module loads: `modsig_<hash>.sig`
  synthesizes extern `FunDecl` nodes from serialized signatures, skipping
  tree-sitter+lowering for fn decls on cache hits (80-fn module: 1.41s →
  1.30s vs the interface-stub path).

### Fixed

- String literals in list literals (`["a", "b"]`) and `List[String]`
  `append` arguments now materialize owned `String` structs (clone +
  insertvalue) instead of storing the raw rodata cstr pointer — previously
  invalid IR (`store { ptr, i64, i64 } <cstr>`) and would-have-aborted
  drop glue.
- Dict literals with String keys/values, `d["k"] = "v"` index assignment,
  list-comprehension string yields, and struct-literal String fields now
  use the same owned-String conversion (dict-literal double-wrap and
  raw-cstr value stores produced invalid IR).
- Member-access field types now resolve from the struct declaration
  (`__ft_<struct>.<field>`) before the heuristic name table — user-defined
  fields no longer default to String (invalid IR on `print(p.n)` and any
  non-coordinate field read).
- REPL interface-stub generation: decl slices respect end-exclusive spans
  (structs no longer absorb the next fn's header) and struct-name
  validation compares contents, not data pointers.

## [0.2.0] — 2026-12-06

First release with a persistent JIT/REPL story: snippets compile as their
own `.so` modules chained by dlopen, so an interactive session only ever
compiles the NEW code.

### Added — language

- Hex integer literals (`0xFF`, `0xdeadbeef`) with full literal-width
  handling; plus a sema check for fn-type parameter mismatches.
- One-line function bodies: `fn f(v as i32) as i32: return v + 5`.
- Unannotated function return types are inferred when the body returns a
  single concrete type.
- REPL forward references across snippets: declare
  `extern fn f(...) as T` in an earlier snippet, define it later — sema
  merges the declaration and definition into one symbol and call sites
  bind through the `.so` chain.

### Fixed — compiler

- Implicit `String` → `cstr` coercion passed the struct ADDRESS instead of
  the string data pointer (miscompilation of any implicit-coercion call).
- Native link fallback (`|| gcc` / `|| clang` segments of the link command)
  had shifted arguments — the output file was treated as an input, so any
  host without `zig cc` could not link. Masked locally by zig's presence.
- Missing-import diagnostics for member calls now name the actual missing
  symbol; a String literal returned from a String-typed function
  materializes correctly.
- REPL: blank lines inside a function body no longer terminate the snippet
  (the blank-line delimiter only applies outside an open body).
- A String literal passed at a String-typed parameter compiled incorrectly.

### Added — JIT / REPL (Flutter-style hot-reload target)

- **Per-module `.so` cache**: each snippet compiles as its own module;
  `repl_stub_cutoff` makes codegen emit `declare` (not `define`) for
  functions from prior chained snippets — the `.so` chain IS the cache,
  nothing prior is recompiled.
- **Struct-layout change detection**: a REPL struct redefinition whose
  field layout changed now reports explicitly that a hot restart is
  required (layout changes alter the by-value ABI); identical-layout
  redeclarations get a distinct message. Layouts are never silently mixed.
- **Fn-typed globals and closures**: calls through fn-typed global
  variables dispatch indirect (they previously collided with the global's
  IR definition); closure literal bodies emit correct IR (bare-return
  bodies and return types); closure thunk names are row-stable across
  snippet modules. Documented semantic: a stored fn pointer binds the body
  present at first load (value semantics).
- **Lazy cross-module resolution**: once the `.so` chain is live, an
  imported module's first full load generates a validated interface stub
  (`extern fn` headers + verbatim type declarations), cached by content
  hash; unchanged modules then parse the stub instead of their full
  source (measured on a 10-module framework: per-snippet sema 128→70ms,
  codegen 61→28ms). Modules with constructs the stub cannot represent
  (one-line/multi-row/modified/async/generic fns, module-level vars,
  macros, classes) keep full-loading. The clangshim now skips its
  unreachable-from-main sweep for shared-library outputs — a `.so`'s
  defines are its interface; the chain references them.

### Toolchain / packaging

- `nizam version` is stamped from the single constant `src/version.nz`;
  release builds carry the tag version, dev builds read the constant —
  no stale baked-in version string anymore.
- **Two-generation self-host bootstrap**: the committed seed may be a
  release cycle behind, so the workflow builds seed → gen1 → gen2; the
  packaged binary is gen2, built by the compiler it ships, gated by a
  gen1 native canary and an explicit `v<version>` stamp check. gen2 is
  committed back as the next seed.
- **SONAME regression fix**: `bootstrap/libtree-sitter-mantiq.so` was
  regenerated without its SONAME (`libtree-sitter-mantiq.so`), which
  makes zig's lld bake the absolute link-time path into `DT_NEEDED` —
  the packaged binary then fails to load off-host (RUNPATH cannot
  redirect an absolute NEEDED). The rebuilt `.so` carries the SONAME,
  the workflow re-asserts it idempotently, and a build step fails
  loudly if the final NEEDED is absolute.
- deb/rpm/arch package versions are stamped from the tag (nfpm.yaml's
  version was hardcoded, so v0.2.0's packages shipped as 0.1.0).
- apt repo `Release` file no longer lists a self-referencing entry.

## [0.1.0] — 2026-12-03

First packaged release (distribution CI): tag-triggered workflow building
the toolchain, deb/rpm/archlinux packages via nfpm, a linux-x86_64
tarball, the Pages-hosted apt repo, and native+wasm release canaries.
