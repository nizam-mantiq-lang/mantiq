# Incremental Builds: Per-Module Objects, Parallel Backend, Content-Hash Cache

*Companion to `compilation-speed.md` (S1/S2). Today every build emits
one ~13MB `.ll` for the whole program and runs a single clang fork on
it (65s `-O2`, 9.4s `-O0`). This document designs the per-module
replacement.*

## Why per-module is the unlock

- **Parallelism**: clang's 65s `-O2` is single-threaded. Per-module
  objects compile on N−1 cores → ~8–12s on 8 cores; `-O0` ~2s.
- **Incrementality**: unchanged modules need no backend work at all on
  rebuilds — the property V/Go exploit for dev loops. One-file edits
  should cost one module's compile, not the program's.
- **Cache composability**: the same content-hash discipline already
  proven by `modiface_`/`modsig_` (REPL) generalizes to object files.

## Design

### Unit of compilation

One `.ll` per *module* (imported source file), not per function: the
compiler already resolves imports into a module graph with module
scopes and module ASTs. Each unit gets:

- its own `.ll` (same emitter, per-module `main_out`/`type_out` buffers),
- its own object (`clang -c module.ll -o obj/<hash>.o`),
- one final link of all objects + precompiled `runtime.o`.

Frontend work per module is independent by construction (sema's module
scopes); the only cross-module contracts are **declares** (extern fn
headers) and **type layouts** (struct sizes) — both already computed
per-module for the interface-stub path.

### Symbol/visibility rules (audit before S1)

- Method names are already module-mangled (`LLVMCodegen_foo` etc.);
  free functions keep their plain names — duplicates across modules
  must be handled exactly as today's single-unit emission does
  (extern+define merge, duplicate-declare filter).
- Cross-module references become `declare` in the referencing unit and
  `define` in the owning unit. The `.so`-chain REPL already proves this
  pattern per snippet (stubbed declares are byte-exact with define
  ABIs) — reuse the same rule.
- Emit no `main` except in the entry module; runtime-glue inclusion
  follows today's zero-runtime overlay unchanged.

### Cache layout

```
~/.cache/nizam/
  obj_<hash>.o          # compiled object for one module
  obj_<hash>.ll         # optional: emitted IR for debugging/diffing
```

`hash = fnv1a32_pair(module_source, compiler_version, target_triple,
opt_level, runtime_abi_version)` — same 16-hex-digit scheme as
`sema_iface_hash`. Compiler version and opt level are part of the key
so `-O0`/`-O2` objects never collide and a new compiler invalidates old
objects automatically.

### Build flow

1. Parse the import graph (unchanged).
2. For each module: compute content hash; if `obj_<hash>.o` exists and
   the *declared interface* (fn signatures + struct layouts) matches
   the current parse, **skip lowering and backend entirely** (this is
   the warm-path win — no frontend cost either).
3. Otherwise: lower + sema + emit `.ll` + compile in parallel with the
   other dirty modules (worker pool of N−1 clang processes; a simple
   spawn-and-wait scheduler is enough — no threads needed in the
   compiler itself).
4. Link all objects (cached + fresh) with lld/mold.

Interface-mismatch rule: if the source changed but the hash matches a
cached object whose interface differs from the current parse, the cache
entry is wrong by definition (impossible unless the hash collides) —
delete and rebuild. Any uncertainty → full rebuild (`--no-cache` still
works everywhere).

### Determinism and the fixpoint

- The bootstrap chain (`chain_stable.sh`) builds with `--no-cache` by
  default, so generation binaries are always from-source; the release
  fixpoint (bit-identical stage_k+1 == stage_k) must hold with caches
  *enabled* too — cached objects must be byte-identical to freshly
  compiled ones (same clang, same flags, same `.ll` bytes; do not embed
  timestamps/paths in objects).
- Cache is advisory: deleting `~/.cache/nizam` at any time is a valid
  action and changes only speed, never output.

## Interaction with existing caches

- `modsig_<hash>.sig` (REPL symbol cache) and `modiface_<hash>.nz`
  (interface stubs) prove content-hash module caching works for our
  sema/lowering pipeline. The object cache reuses the same hash inputs
  and adds compiler version/opt level.
- The REPL's per-module `.so` chain is the dynamic twin of this design:
  in the REPL, each snippet's object is dlopen'd instead of linked. Keep
  the two flows separate (REPL keeps its `.so` chain; batch gets `.o`
  cache) but share the hash helpers and the per-module emitter.

## Expected numbers (self-compile, 8 cores)

| State | Backend | Frontend | Total |
|---|---|---|---|
| Today | 65s (-O2) | ~44s | 109s |
| S0 `-O0` | 9.4s | ~44s | ~54s |
| S1 parallel `-O0` | ~2s | ~44s | ~46s |
| S1 parallel `-O2` | ~10s | ~44s | ~54s |
| S2 warm (1 module dirty, `-O0`) | ~0.2s | ~0.5s (interface check) | **~1s** |
| S2 warm (1 module dirty, `-O2`) | ~1s | ~0.5s | **~2s** |
| S2 cold (all dirty, `-O2`) | ~10s | ~44s | ~54s |

Warm dev loops are the goal: **1–2s regardless of opt level**, which is
the V dev experience in practice (V's cold numbers are better only
because its backend is direct — S3 closes that separately).

## Implementation slices (each independently landable)

1. **S1a — per-module emitter**: emit `obj/<module>.ll` per module with
   the correct declare/define split; build driver links objects. Gate:
   53/53 + hello-world and self-compile binary diff vs single-unit.
2. **S1b — parallel backend**: worker pool compiling dirty units;
   timing report per unit. Gate: same outputs, wall-time improvement
   recorded in the chain log.
   **Landed (2026-12-12):** `compile_per_module` now runs pass 1
   (serial per-unit IR emission — codegen state is shared) and pass 2
   (a bounded fork/exec pool over `zig cc` per unit, reaped with
   `waitpid(-1)`). Pool width = `min(nproc, 4)`, capped again by
   `MemAvailable/300MB` (each backend job peaks ~300MB on the large
   units), overridable with `NIZAM_PM_JOBS`; units are spawned
   big-IR-first (≥512KB bucket) so the expensive backend compiles start
   before cheap units fill the pool tail. Backend probe: `zig cc` when
   zig is on PATH, else **clang** (gcc cannot parse `.ll`); the
   per-module link gained the same zig→gcc→clang fallback chain the
   single-module link already had. Measurements on the 2-core/15GB box
   (self-compile, `--no-cache`):
   | variant | wall |
   |---|---|
   | debug single-unit | 19.5s |
   | debug per-module serial (jobs=1) | 25.7s |
   | debug per-module jobs=2 | 20.8s |
   | debug per-module jobs=4/8 | 23.8s / 24.3s (oversubscribed) |
   | release single-unit | 96s |
   | release per-module jobs=2 (clang units) | **44.1s (2.2×)** |
   | release per-module jobs=2 (zig units) | 47.8s |
   Debug-mode per-module ≈ single-unit on 2 cores (the pool claws back
   the per-invocation overhead); the win concentrates in `-O2` backend
   time, which is exactly the release/chain case. On the 4-core/1GB dev
   box the self-compile went 84s → 69s (pool width 3 via the
   MemAvailable cap).
3. **S2a — object cache**: content-hash `.o` reuse with interface
   check; `--no-cache` bypass. Gate: warm rebuilds byte-identical;
   cache-delete always safe.
   **Landed (2026-12-12):** per-unit objects cached under
   `<cache_dir>/pmobj/<key>.o` with
   `key = hash16(hash16(.ll content) | optmode | exe_sha)` (hash16 =
   the repo's FNV-1a 32-bit pair; exe_sha pins the compiler generation
   so bootstrap fixpoints never consume a foreign generation; optmode
   separates dbg/O0/O2). Hits copy the cached `.o` into place and skip
   the backend pool; misses compile then store. Reported as
   `per-module cache: N/M units reused`. Self-compile: cold ~113s,
   warm **39.8s with 19/19 reused, output byte-identical** (same
   sha256); `--no-cache` bypasses entirely. The remaining warm cost is
   per-unit frontend re-lowering + link — S2b's target.
4. **S2b — frontend skip**: unchanged modules skip lower/sema via the
   interface hash (reusing modsig machinery). Gate: chain 53/53 warm.
   **Status (2026-12-12):** a per-unit `.ll` cache keyed on
   `hash16(own file + others' interface hashes)` was attempted and
   **REVERTED**, for two independently measured reasons:
   (1) *Soundness* — the per-unit `generate()` is NOT a pure function
   of (own file, others' interfaces): it reads cross-unit IN-MEMORY
   registries populated during earlier units' generate calls
   (`type_aliases.__ft_<struct>.<field>` member-type entries,
   `struct_sizes`, drop-glue markers). With earlier units' generates
   skipped, later units mis-resolve cross-unit struct layouts
   (observed on the 15GB box: runaway allocation → brk storm → OOM
   kill; passed under strace only by heap-layout luck).
   (2) *Economics* — a registry pre-pass (all units' `generate()` in a
   null-emission mode) makes the cache sound but saves nothing: a
   suppressed generate costs the same as a real one (warm self-compile
   15.19s user with pre-pass+.ll-cache vs 14.63s for the `.o` cache
   alone). The generate cost is the full-AST walk + registry lookups,
   not IR text building — emission-suppression removes ~0% of it.
   Landed instead: batch builds WRITE `modsig_<contenthash>.sig`
   interface texts (skip-if-exists; modules with top-level globals or
   fn-default-args are marked uncacheable — defaults are injected at
   CALL sites, so a default-value change must invalidate callers). The
   sound warm-loop lever is skipping tree-sitter+lower+sema for
   unchanged modules (modsig machinery, REPL-proven) — generate-skip
   only pays after the AST walk itself shrinks. The `.o` cache (S2a)
   remains the warm-loop workhorse: content edits that don't change IR
   reuse 19/19 objects, byte-identical output (the old crash scenario
   now passes at 16.4s warm on the 2-core box).

## Open questions to resolve in S1a

- Cross-module generic monomorphisation (today's post-declare re-run)
  must map cleanly to per-module units: monomorphised instances are
  emitted in the *instantiating* module with a deterministic mangled
  name — needs an explicit rule, not an accident.
- Global initializers (`global_init_exprs`): their execution order is
  currently single-unit order; per-module objects need a defined init
  order (entry-module-first, then import order) with a test for
  order-sensitive inits.
- Duplicate `main` detection across units (should error exactly as
  today, not silently pick one).
