# Boosting Compilation Speed Toward V-Lang Levels

*Status: research (baseline measured 2026-12-09). Companion docs:
`backend-alternatives.md` (backend shootout), `incremental-builds.md`
(per-module cache + parallel compile design).*

## Baseline (this machine, 2026-12-09)

Self-compile of the compiler (`src/main.nz` + imports, ~66k LOC Nizam):

| Stage | Wall time | Share |
|---|---|---|
| Full build (`nizam-new build src/main.nz`, `-O2` backend) | **109.2s** (78.0s user) | 100% |
| `clang -O2 -c` on the emitted `.ll` alone | **65.4s** | **60%** |
| `clang -O0 -c` on the same `.ll` | **9.4s** | 14% of `-O2` |
| Frontend + IR emission + link (109 − 65) | ~44s | ~40% |

The emitted IR is **359,513 lines / 13.1 MB** for ~66k source lines
(≈5.4× expansion). REPL per-snippet costs are already tuned
(J1a + decl-defer + `-O0`: p50 14ms, p95 200ms) — the *batch* build is
where the time lives, and **backend optimization dominates it**.

## What V actually does (verified upstream)

- V compiles ≈**110k lines/sec/core with the Clang backend** and
  ≈**1M lines/sec/core with the x64 and tcc backends** (i5-7500).
  Self-compile is **<1s** by default; the `-prod` (GCC/Clang `-O2`/`-O3`)
  build of the same compiler takes **~8–10s** — an order of magnitude
  slower, and V accepts that split deliberately.
- Default dev backend is **tcc** (direct object emission, no optimizer)
  and the newer **native x64 backend**; optimized builds opt into
  GCC/Clang. Speed comes from *not running an optimizer in dev*, direct
  object emission (no IR round-trip, no driver), and a small single-pass
  frontend.
- Corroborating data points: Jai's x64 backend ≈**16× faster** than its
  LLVM backend; cproc/**QBE** builds BearSSL in **1.30s vs Clang -O2
  5.05s** (≈4× faster, ~70–75% of the runtime performance);
  Go ships only a direct backend (no LLVM) with per-package caching.

**The V recipe is a build-mode split, not magic:** a *fast path*
(direct/tiny backend, zero optimization) for development and an *opt
path* (LLVM `-O2`) for release. We currently run the opt path on every
build, including dev loops and the bootstrap chain.

## Gap analysis

| V ingredient | Our current state | Gap |
|---|---|---|
| No optimizer in dev | Every build runs `clang -O2` (65s of 109s) | **Largest, cheapest win** |
| Direct object emission | Textual `.ll` → clang fork per build | QBE/direct backend is the structural fix |
| Per-package caching + parallelism | One 13MB `.ll` for the whole program | No per-module objects, no parallel backend |
| Small single-pass frontend | ~44s frontend+emit (self-hosted, tree-sitter, arena) | Needs per-stage profiling; interface caches exist (modsig) but are REPL-only |
| Fast link | collect2/gcc driver | lld/mold + precompiled `runtime.o` |

## Phased plan (estimated cumulative wall time for self-compile)

### S0 — Dev builds default to `-O0` (LANDED 2026-12-09, measured ~2.5×)
`nizam build` now defaults to `clang -O0`; `--release` restores
`-O2`/`-Oz`, `--debug` keeps `-O0 -g`. Chain scripts
(`chain_stable.sh`, `rtunlink_chain.sh`, `selfhost_chain.sh`,
`selfhost_bootstrap.sh`) are pinned to `--release` so the release
pipeline is unchanged. **Measured: 109s → 44s self-compile** (2.5×).
**J1a landed (2026-12-12):** the native single-module compile+link and
the `--per-module` unit pool now prefer system **clang** (zig cc and
gcc follow as fallbacks; the python-ext path already did). clang starts
~3× faster than zig cc (~130ms vs ~195–420ms per invocation) and beat
it on the release per-module self-compile in the idle-window A/B
(44.1s vs 47.8s on the 2-core box, same binary state). wasm32-wasi and
the freestanding link stay on zig (cross-target libc handling); the
aarch64 freestanding link keeps zig's `--target`. Chain gate 53/53
with clang-first on the 15GB box (clang 18).

### S1 — Per-module objects + parallel backend (weeks, ~4–8× on -O2)
**S1a landed behind `--per-module` (2026-12-10, opt-in):** one `.ll` per
loaded module, cross-module fns as stub-declares (the batch analogue of
`repl_stub_row`), per-unit object compiles, one link. Small multi-module
programs verified byte-behavior-identical (`7` from `add(3,4)`).
Per-unit isolation required resetting within `generate()`:
`defined_functions`, `external_decls`, `defined_types`, output buffers,
and string-literal interning (private `@.str.N` constants may repeat
across units — named types are link-invisible). Runtime glue, global
runtime inits, and the entry `main` are gated to the entry unit.
**S1a complete (2026-12-11, `e636d28`):** `--per-module` self-compiles
the compiler and the resulting binary is correct. Four fixes were
needed: (1) drop glue re-defined per unit — dedup now keys off
`type_aliases` (persists across units), non-first units emit declares;
(2) runtime glue (`mantiq_malloc` etc.) collided with std.mem's own
definitions — `rt_body_missing` now skips glue fns the program itself
defines (via persistent `program_functions`); (3) the global-pass
StringLiteral truncation left a stale NUL terminator, so later
strlen-based appends read past the rollback point — now NUL-terminates
at the truncation offset; (4) a batch early-return in `emit_var_decl`
skipped EVERY local initializer in non-entry units (allocas emitted,
inits dropped, uses read garbage) — removed; module-level globals
never flow through `emit_var_decl`. Multi-module equivalence verified
(loops, lets, cross-module calls, globals in non-entry modules).
`--per-module` on the compiler's own source is still slower today
(~84s vs 44s single-unit) because emission is serial and the merged
root is re-lowered per unit; S1b (parallelism) and S2 (cache) are
where its wins come from.
Stop emitting one 13MB `.ll`: emit **one `.ll` per imported module** and
compile them **in parallel** (N−1 cores), linking once at the end.
`-O2` backend time 65s → ~8–12s on 8 cores; `-O0` ~2s. This is also the
enabler for S2's content-hash cache. Prereqs: per-module symbol
visibility/mangling audit (my names are already module-mangled for
methods), duplicate-declare filtering across units, and a linker step
that matches today's zero-runtime overlay exactly.

### S2 — Content-hash incremental cache (weeks, warm dev loop → seconds)
Per-module object cache: `~/.cache/nizam/obj_<module-content-hash>.o`.
Unchanged modules (by full content hash, same scheme as `modsig_`)
skip both frontend lowering *and* backend compile on rebuilds; changed
modules recompile in parallel. Steady-state dev loop (one file edited)
targets **1–5s warm** regardless of `-O0`/`-O2`. Correctness rules:
cache key includes compiler version + target + opt level; cache is
advisory (delete on any mismatch, full rebuild always available);
bootstrap fixpoint (`chain_stable.sh`) must never consume cached
objects from a different generation.

### S3 — QBE or direct backend for dev (research-tier, ~10–60× backend)
- **QBE** (recommended first step): add a QBE-IR emitter alongside the
  LLVM-IR emitter (same AST, second backend). QBE's numbers (≈4× faster
  than Clang -O2, ~70–75% of its runtime perf) would put our backend at
  ~2–3s for self-compile *with* optimization. QBE is ~8kLOC C99 — small
  enough to vendor, matching our zero-dependency discipline.
- **Direct x86_64 emitter** (V/Jai/Go approach): the full-speed option
  (~16× backend). Largest project; only justified after S1/S2 land and
  measurements still hurt. Keep the LLVM emitter as the reference for
  differential testing (our "same artifact, two speeds" story).

### S4 — Frontend tuning (continuous)
Instrument per-stage time with the existing perf hooks
(`mantiq_perf_now_ns`, `PerfState`) and report per-module frontend cost
in `--profile` output. Candidates: module interface caches (generalize
`modsig_` from REPL to batch builds), avoiding repeated lower/sema of
unchanged modules (S2 already skips these), StringBuilder/IR-emission
allocation pressure (leak-mode arena makes this cheap already).

## Target trajectory (self-compile, this machine)

| Milestone | Wall time | vs today |
|---|---|---|
| Today (`-O2` everywhere) | 109s | 1× |
| S0 `-O0` dev default (measured) | **44s** | **2.5×** |
| S1 parallel `-O0` backend | ~45s | 2.4× |
| S2 warm incremental (1 file changed) | **1–5s** | 20–100× |
| S3 QBE backend (cold, optimized) | ~10–15s | 7–10× |
| V-clang parity (~110k LOC/s cold) | ~1–2s | research-tier |
| V-x64/tcc parity (~1M LOC/s) | <1s | direct-backend-tier |

## Measurement methodology (required per slice)

1. **Self-compile benchmark**: `time nizam-new build src/main.nz
   --no-cache` — p50 of 5, plus `clang -O{0,2} -c` on the emitted `.ll`
   for the backend split (the method used for this doc's baseline).
2. **Per-stage profile**: `--profile` dump (parse/lower/sema/borrowck/
   emit/backend/link) per module — land the instrumentation with S0 so
   S1+ decisions are data-driven.
3. **REPL 101-snippet regression** (existing): p50/p95 snippet latency
   must not regress; per-module objects must keep the `.so` chain
   semantics identical.
4. **Gates**: chain_stable 53/53, wasm 9/9, zero-runtime A/B/C; release
   chain keeps `-O2` and must produce bit-identical binaries to the
   pre-change `-O2` path (fixpoint guard).
5. **Runtime perf sanity**: portstress + self-compile-of-compiler
   runtime (the compiled compiler's own speed) so `-O0`-built dev
   compilers don't silently slow the *next* generation's build.

## Risks

- **Two build modes = two correctness surfaces.** Mitigate by keeping
  `-O2` in the release chain and adding a dev-mode suite, not by
  deleting the opt path.
- **Cache trust** (the classic failure of build caches): advisory-only,
  content-hash keyed, easy `rm -rf ~/.cache/nizam` escape hatch, and a
  `--no-cache` flag everywhere (already exists).
- **Per-module codegen assumptions**: today's single-unit emission may
  hide cross-module inlining/order dependencies — S1 must land with the
  full gate + binary diff of a hello-world and of the compiler itself.
- **QBE/direct-backend ABI drift**: zero-runtime overlay and
  struct-layout ABI must match the LLVM emitter exactly; differential
  test both emitters on the 53-suite.
