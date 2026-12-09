# Backend Alternatives for Compilation Speed

*Companion to `compilation-speed.md`. Goal: choose the dev-mode backend
that gets us nearest to V's ~110k LOC/s (Clang) and ~1M LOC/s (tcc/x64)
without breaking zero-runtime gates, wasm targets, or the textual-IR
artifact identity used by the JIT/research story.*

## The candidates

| Backend | Cold self-compile backend time | Runtime perf vs `-O2` | Effort | Notes |
|---|---|---|---|---|
| `clang -O2` (today) | 65.4s | 100% | 0 | Release path; keep forever |
| `clang -O0` | 9.4s | ~60–80% (workload-dependent) | **days** | S0 default for dev |
| `zig cc` vs `clang` | ~1.3–3× clang's per-unit cost | same | days | J1a already prefers system clang when present |
| `tcc` | ~1M LOC/s (upstream) | poor (no optimizer) | weeks–months | **Cannot read LLVM IR** — needs a C emitter |
| `qbe` | ≈4× faster than Clang -O2 (cproc/BearSSL) | ~70–75% | weeks | QBE-IR emitter; ~8kLOC C99, vendorable |
| libLLVM in-process (ORC) | ≈ same optimization time as clang | 100% | weeks | J1b already rejected for REPL; not the main lever |
| Direct x86_64 emitter | ≈16× faster than LLVM backend (Jai) | ~70–90% initially | months | V/Jai/Go approach; research-tier |
| Linker: lld / mold | link step seconds → sub-second | n/a | days | Plus precompiled `runtime.o` |

## 1. `clang -O0` (do first)

65s → 9.4s on our own 13MB `.ll`. This is the single cheapest 7× backend
win available. The runtime-perf cost is real but dev-mode-only; release
artifacts keep `-O2`. REPL has run `-O0` since J1a with byte-identical
outputs, so correctness risk is low. Watch for UB-dependent behavior
(`Any` unchecked unboxing is UB by contract — `-O0` vs `-O2` can expose
different latent bugs; that's a feature, not a bug: it surfaces them).

## 2. QBE (recommended structural step)

QBE is a small SSA backend (~8kLOC C99) claiming ~70% of LLVM's runtime
performance in 10% of the code; cproc+QBE builds BearSSL **1.30s vs
Clang -O2 5.05s** (≈4× faster, ~73% runtime perf). For us that maps to
~65s → ~16s *optimized*, or ~2–3s with per-module parallelism (S1).

- **Work**: a second IR emitter (QBE's IL is SSA like LLVM's but smaller
  and less strict — no full C compatibility constraints). Our codegen
  already centralizes emission (`main_out`/`type_out` StringBuilders),
  so the port is a new sibling emitter, not a rewrite of sema/lower.
- **Fit**: vendorable (zero new external deps), text-based IR (keeps the
  "same text, two speeds" artifact-identity claim alive), direct object
  output (no clang fork).
- **Risks**: ABI/layout must match the LLVM emitter exactly (struct
  layouts, `{ ptr, i64, i64 }` slices, calling convention); QBE has no
  wasm backend — the LLVM emitter remains mandatory for wasm32-wasi and
  stage3/stage4. Treat QBE as native-dev-only.

## 3. tcc (probably not for us)

tcc's speed is the V-dev recipe, but **tcc cannot read LLVM IR** — it
would require a third, C emitter. A C emitter is a bigger semantic
surface than QBE-IR (ownership/drop glue, pointer aliasing rules,
struct-passing ABI all become C-semantic problems) and buys no runtime
optimization at all. If a direct emitter ever happens, x86_64 (below)
beats tcc on both effort-adjusted speed and artifact control. Only
revisit if a C backend becomes desirable for *other* reasons
(bootstrap-on-any-C-toolchain portability).

## 4. libLLVM in-process (ORC) — still not the lever

`LLVMParseIRInContext` + `LLVMOrcLLJIT` removes the clang *process* and
file I/O, not the *optimization time*, which is 60% of our build. J1b
already reached this conclusion for the REPL (p95 200ms was fine
without it). Revisit only if process overhead ever dominates again
(e.g. thousands of tiny per-module objects, where in-process parsing of
many small units could matter — S1 should measure that case).

## 5. Direct x86_64 emitter (research-tier)

The V/Jai/Go answer: no IR at all — AST → machine code, simple register
allocation, no optimizer. Jai reports ~16× backend speedup vs LLVM.
This is the only route to V-x64/tcc parity (<1s self-compile), and it is
a multi-month project: instruction encoding, calling convention, object
format (ELF), plus keeping zero-runtime overlay symbols intact. If
pursued, do it *after* S1/S2 so the emitter benefits from per-module
caching and can be differential-tested against the LLVM emitter on the
53-suite. Do not start it for latency alone — S0–S2 already cover most
of the practical gap.

## 6. Link step: lld/mold + precompiled runtime

- Swap the final link to `ld.lld` (or mold where available) instead of
  the gcc/collect2 driver; measure first (our links are small by design —
  zero-runtime discipline keeps emitted programs tiny).
- Precompile `runtime.c` once per toolchain version into `runtime.o`
  (currently compiled on the link line for some paths); cache under the
  toolchain's cache dir with a version stamp.

## Decision matrix (recommended order)

1. **S0**: `clang -O0` dev default (+ system clang over zig cc). Days, ~2× total.
2. **S1/S2**: per-module objects, parallel backend, content-hash cache.
   This also makes *every* subsequent backend faster by construction.
3. **S3**: QBE emitter for native dev (keeps optimization, ~4× backend).
4. **S4**: direct x64 only if measurements still demand it.
5. **Not now**: tcc (needs C emitter), libLLVM (wrong bottleneck).

## Compatibility constraints (do not break)

- **Zero-runtime gates A/B/C**: emitted programs keep no C runtime; the
  weak-linkage overlay must resolve identically under any backend.
- **wasm32-wasi + stage3/stage4**: LLVM-IR path stays mandatory; new
  backends are gated out of wasm exactly like the JIT is today.
- **Bootstrap fixpoint**: `chain_stable.sh` (53/53) must pass with each
  new backend *as both builder and built*, and the release `-O2` chain
  must keep producing the release binaries.
- **Textual-IR identity**: any new emitter keeps a textual IR artifact
  (QBE-IR counts) so the JIT's "same text, two speeds" claim and the
  paper's evaluation assets remain valid.
