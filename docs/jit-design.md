# JIT Design (PROPOSED — not implemented)

Status: **design only**. No code in this plan has been written. This doc is
the engineering record; the research framing lives in `research/jit-design.md`.

## Current State (verified Nov 2026)

- The **legacy Zig compiler** (`mantiqz/mantiq-compiler/src/jit.zig`, 142
  lines) had a working JIT backend: *compile-link-load* — write snippet LLVM
  IR to `.ll`, `zig cc -shared -fPIC` → `.so`, `dlopen`, `dlsym("main")`,
  call, keep the handle. Cross-snippet visibility by passing **all previous
  `.so` files** as linker inputs. REPL architecture in Decision 0035
  (persistent arena/sema/typechecker state, synthetic `main` generation,
  snippet counter). Linkage-error handling in Decision 0020.
- The **self-hosted compiler** (`mantiq/src/`) has **no JIT and no `repl`
  command** — the CLI dispatch is `version | check | fmt | build | run`
  only. The REPL/JIT was never ported past the Zig bootstrap.
- Everything today is AOT: native ELF, wasm32-wasi, python-ext `.so`. `run`
  = `build` + immediate execute of the artifact.
- Codegen emits **textual IR** (StringBuilder → `.ll` file) and shells out to
  clang/zig via `system()`; the compiler binary does **not** link LLVM.

## Goals

1. Restore interactive execution on the self-hosted compiler: `nizam repl`
   (both LanguageModes, per Decision 0035's interface).
2. Keep every existing gate green (chain 50/50, wasm 9/9, zero-runtime 3/3).
3. Phased: land value early (port the proven dlopen design), then deepen.

## Non-Goals (for this plan)

- No wasm JIT. V8 tiering the wasm we emit already; a wasm-hosted JIT of
  native output is incoherent. JIT is **native-only**.
- No interpreter. The language has none, and adding one doubles the
  semantic surface (every borrowck/typecheck rule twice). Tiering starts
  from the AOT pipeline, not from an AST walk.
- No bytecode cache format change.

## Hard Constraints (discovered, not assumed)

1. **Bootstrap**: compiler source must keep compiling under the frozen
   bootstrap chain (`chain_stable.sh` → promote). Any new dependency must
   not break the 50-suite gate.
2. **stage3/stage4 are wasm**: the compiler-as-wasm cannot link libLLVM and
   has no `dlopen`. Any JIT support in `src/main.nz` must be **gated out of
   the wasm build** exactly like python-ext is today ("python FFI is
   64-bit-only" precedent, `src/main.nz` ~line 123).
3. **Textual IR**: codegen has no LLVM-C API usage. An in-process JIT must
   consume `.ll` text (LLVM-C: `LLVMCreateMemoryBuffer` +
   `LLVMParseIRInContext`) or stay out-of-process.
4. **Zero-runtime gates**: Gate A (native, 25080 B, 0 undefined runtime
   symbols) applies to *emitted programs*, not the compiler binary — but a
   JIT'd snippet must still satisfy the same overlay rules (F6 weak-linkage
   overlay) or `run`-mode parity breaks.
5. **Borrowck is per-function CFG**: NLL state does not survive snippet
   boundaries today. REPL cross-snippet loans (a borrowed global in
   snippet 3 used in snippet 7) are semantically uncharted — see research
   doc R2.

## Phased Plan

### J0 — Port the compile-link-load REPL (target: 1–2 slices)

Port `mantiqz jit.zig` semantics into the self-hosted tree, native-only:

- New `nizam repl [nizam|mantiq]` command in `src/main.nz`, gated off for
  wasm targets (constraint 2).
- Persistent objects across snippets, mirroring Decision 0035's table:
  arena (`mantiq_ast_alloc` region), `Sema` (+ `global_scope`), `TypeChecker`,
  globals map (`name -> llvm type string`), snippet counter.
- Per snippet: full pipeline → textual IR → `zig cc -shared -fPIC` (+ all
  previous `.so` files) → `dlopen` → `dlsym` synthetic entry → call.
- Synthetic `main` generation with `external global` decls for prior
  globals (port of Zig codegen 1052–1144 behavior).
- Fresh-eyes check on Decision 0020's failure classes (duplicate symbols
  across `.so`s, missing declares) with the *new* mangled-name scheme.
- Gate impact: none expected — the REPL is an additive CLI path; the 50
  suites don't exercise it. Add a smoke probe under `probes/`.

Exit criteria: `nizam repl` runs the Decision 0035 example session
(`1 + 1`, `let x = 42`, multi-line fn, macro) in both language modes;
native `run`/wasm/zero-runtime gates unchanged.

### J1 — Kill the per-snippet `zig cc` fork (1 slice)

The dominant REPL latency is the out-of-process clang invocation per
snippet. Two options, in preference order:

- **J1a — shared-object reuse**: keep the pipeline per snippet but batch
  into a persistent *session module*: accumulate IR text, only invoke
  clang when the user *executes* something. Fewer, larger `.so`s.
- **J1b — in-process LLVM-C ORC**: link `libLLVM` into the native driver
  (NOT stage4 — constraint 2), `LLVMParseIRInContext` on our own textual
  output, `LLVMOrcLLJIT` lookup + run. No fork, no file I/O. This is the
  real JIT; it is also where libLLVM's size/ABI cost lands on every native
  compiler build, which is why it is not J0.

Measure: snippet→result latency, p50/p95, before/after (J0 baseline vs
J1a vs J1b), session memory growth over 100 snippets.

**Measured (101-snippet session: 35 fns, 10 structs, 10 const globals,
44 executing; per-snippet driver over the REPL pipes):**

| stage | total | p50 | p95 | max | clang forks |
|---|---|---|---|---|---|
| J0.2 | 51.4s | 482ms | 628ms | 2092ms | 100 |
| J1a | 48.2s | 467ms | 517ms | 1149ms | 44 |
| J1a + decl-defer + `-O0` | 8.5s | 14ms | 200ms | 219ms | 44 |

- J1a deferral: declaration-only snippets (no synthetic-`@main`
  statements, no runtime init stores, no user main) skip the clang fork
  AND the `.so` link entirely — codegen reports pending work via
  `repl_pending_stmts`, the source still accumulates. 57/101 snippets
  deferred in the measured session.
- Linker: REPL `.so`s always contain fresh IR (accumulated decls are
  re-emitted per snippet), so zig's compilation cache never hits and
  `-O2` costs ~420ms of clang per executing snippet. `-O0` halves that
  (~195ms); system `clang -O0` (probed via `access("/usr/bin/clang")`,
  zig cc `-O0` fallback) cuts it to ~130ms. Regular builds keep `-O2`.
  Fresh-compile trap: benchmarking the link on an already-compiled `.ll`
  measures a zig cache hit (~120ms) and looks fine — always use fresh
  content.
- `.so` chain depth does not inflate link time (116ms with a 40-`.so`
  chain vs 121ms without) and executor RSS is flat (11→12.5MB over 101
  snippets; each `.so` is ~20-50KB of code). Compiler RSS grows linearly
  (~1.2MB/snippet, 5→128MB over 101) — re-parsing the growing
  accumulated source; a J2 concern for very long sessions.
- **Decision: J1b not needed.** p95 = 200ms is under the 300ms trigger;
  the fork's residual cost (~130ms) is clang compiling fresh IR, not
  process overhead, and in-process ORC would pay the same compile cost
  plus libLLVM on every native build. Revisit only if snippet IR grows
  to where -O0 codegen dominates the interactive experience.

### J2 — Incremental session state (1–2 slices)

- Redefinition support (0035 explicitly lacks it): shadow-or-error policy
  decision, likely shadow-with-warning, old symbol remains reachable via
  its versioned `.so`.
- Persistent compiled cache: reuse the existing `--cache-dir` machinery to
  key `.so`s by (snippet hash + session lineage), enabling session
  resume (`nizam repl --resume`).
- Cross-snippet `declare` accuracy: emit declares from the *sema symbol
  table*, not from textual scanning. (Resolved — see the stale-bullet
  note after slice 3: codegen emits declares node-driven at call sites.)

**Slice 1 landed — redefinition via row-aware versioned symbols.** A
top-level `var`/`fn` redefined in a later REPL snippet no longer fails
with E0102. Instead of shadow-with-warning, the sharper scheme: v0 keeps
the plain name and vN >= 1 is renamed to `name.rN` at declare time (sema
mutates the decl node; codegen untouched — it sees only rewritten names,
and `global_types`/`global_vars` key off them automatically). Every
reference is rewritten row-aware: the active version is the greatest one
whose declaration row is <= the reference's row, with a tie (a decl's own
initializer) taking the previous version — so `var x = x + 5` still
reads the old value. Rows are the 0-based tree-sitter rows of the
accumulated session source, which is re-parsed per snippet, making rows
and version numbering deterministic; the registry (base name ->
comma-joined ascending rows) lives on the fresh-per-compile `Sema`.

Why this beats shadow-with-warning: it is fully general — a redefinition
may change type or signature, because each reference resolves its own
version's symbol and type. Old code keeps working not by semantic mercy
but mechanically: the external-linkage `.so` interposition that already
persists v0 values across snippets keeps earlier-row code bound to v0
(re-emitted old-row code in newer `.so`s is a dead copy of the same
name). Signature-changing redefinitions compose: earlier rows call v0
with the old signature, later rows call `.r1` with the new one.

Resolution sites: `resolve_pass`'s Identifier branch covers inits, call
callees/args, conditions; the typechecker's assignment-`=` LHS is
rewritten there (resolve_pass skips `=` LHS — struct-literal field keys
ride the same node shape, guarded by the registry hit). Semantics note:
a statement after the redefinition binds to the NEW version (s3 calls
after a signature-changing `sq` redefinition take the new signature);
build mode still reports E0102 (the flag is REPL-only, set from
`start_repl` next to codegen's `set_repl_mode`). Interaction with J1a
deferral is automatic: a constant-init redefinition (`var y = 20`) has
no runtime store, so the snippet defers and the initializer rides to the
next executing `.so`; a non-constant init (`var z = z + 41`) runtime-
stores to `@z.r1` and executes immediately. Versioning overhead on the
101-snippet regression: total 8.7s vs 8.5s, outputs byte-identical.

**Slice 2 landed — session save/resume.** `nizam repl --resume [path]`
reloads the saved session source into the accumulation buffer WITHOUT
executing it (the min_row filter already keeps past statements out of
synthetic mains). The session source auto-saves on every committed
snippet (only when the source grew — JITERR paths don't write) and at
exit, defaulting to `$HOME/.cache/nizam/repl_session.nz`; `--resume`
accepts an explicit path, and mode words (`nizam`/`mantiq`) are never
consumed as paths. This makes sessions crash-resilient: SIGKILL
mid-session, `--resume`, and the definitions are back. Restored on
resume: the full compile context (sema symbol table via re-parse, fns,
structs, const globals — each versioned symbol's registry is rebuilt
from the same rows, so J2 version numbering is stable across resume).
Not restored: runtime-computed global values (non-constant inits'
stores belong to the past and don't replay; they'd need a value-dump/
replay mechanism — future work, together with the `.so` cache keyed on
snippet hash + lineage if recompiles on resume ever matter; today
resume recompiles nothing).

**Slice 3 landed — compiler-RSS recycle.** The compiler runs in
deliberate leak-mode: `mantiq_free` is a no-op because by-value
List/String copies alias node-owned storage and real frees corrupt the
AST (UAF SIGSEGV under borrowck auto-drop), and the arena/intern
"resets" are no-ops for the same reason. So the ~1.2MB/snippet
compiler-RSS growth is architectural, not a bug. Rather than unsafe
frees, the REPL bounds RSS by **recycling the process**: when RSS
crosses a threshold (default 256 MB, `NIZAM_REPL_MAX_RSS` env to
override — keep it above the ~60 MB fresh-process baseline or every
snippet re-recycles), the REPL saves the session + writes the prev-`.so`
link chain to a `<session>.sos` sidecar, re-raises `RLIMIT_STACK` to
unlimited (`ulimit` is process state and does NOT survive execvp;
rlimits and the wrap's exported CPATH/LD_LIBRARY_PATH do), and
`execvp`s itself with `--resume`. The ctypes executor child survives
execvp (pipe fds carry no CLOEXEC): the recycled image reads the fd
numbers from `NIZAM_REPL_EXEC_IN_FD`/`EXEC_ERR_FD` env and **adopts**
the executor instead of spawning a second one, so every dlopen'd `.so`
and all runtime values persist across recycles; `NIZAM_REPL_SNIP_NO`
keeps artifact naming continuous. This converts an unbounded leak into
a bounded sawtooth with zero user-visible impact: old fns callable,
values preserved, new fns composable (verified: `triple(5)=15 x=20`
before and after a recycle; `quad(6)=24` defined after).

Two subtle bugs surfaced on the way, both fixed: (1) the executor-spawn
guard's failure branch (`else: close(fds_in[0]) ...`) ran in the adopted
image with all four fd slots still uninitialized — zero-filled fresh
heap made it `close(0)`, killing stdin (read EOF → instant "bye");
slots are now -1-initialized and each close guarded. (2) `execvp`'d
image died silently because the wrap's `ulimit -s unlimited` was lost —
fixed with `setrlimit(RLIMIT_STACK, RLIM_INFINITY)` before exec.

- Cross-snippet `declare` accuracy: RESOLVED / stale bullet — since the
  J0.2 node-driven codegen, external declares are emitted at the call
  site whenever the callee isn't defined in the current module (codegen
  `external_decls`), never by scanning prior snippets' text. The
  remaining `rt_decl_present` scans are per-module runtime-glue checks
  (sqrt/ceil/CPython linkage), not cross-snippet.

#### Self-JIT feasibility proof (`0594729`)

The dogfood for hot reload / hot restart: the compiler's own formatter
module (`src/fmt.nz`, 69KB, 1606 lines) loaded into the REPL and
executed through the JIT chain. Enablers landed with this section:

- REPL snippets compile as pseudo-path `<anchor>/repl.nz`, so sema's
  import walk-up resolves `from std.string import ...` against the
  compiler's own source tree (`NIZAM_REPL_SRC_ROOT` env, then the
  CWD-relative `mantiq/` tree, then `compiler_lib_dir()`).
- Runtime-init lift: aggregates (String, structs) now store whole
  value registers in the synthetic-main init block (`is_struct_byval`
  check), and the block is gated on `repl_mode` instead of
  `repl_stmt_min_row > 0` so the first executing snippet of a fresh
  session emits non-constant var inits (previously silently dropped —
  `String.make(...)` inits read back as zeroinit).

Measured (cand gate-approved build, warm):

- `repl --resume <file>` loads the whole 1606-line module verbatim and
  compiles + executes it in ~6s total (blank-line snippet delimiters
  fragment fn bodies with internal blank lines; resume-file loading
  avoids that — use it for whole modules).
- Hot reload: redefining a top-level fn (sema `.r1` versioning) binds
  new code to the new version — `greet` redefined from `v+1` to
  `v+100`, subsequent `greet(5)` returned 105. Version binding is
  row-based (`repl_active_version`): code written before a
  redefinition keeps calling the old version.
- Hot restart: the RSS-recycle exec (`--resume`) reloaded the session
  mid-demo; executor adopted, global values persisted across cycles.
- Cross-snippet fn calls work when ordered leaves-first
  (`dbl`→`quad`, `fwd_b`→`fwd_a`).

Known gaps for Flutter-style UI hot reload (the target use case):

- Forward refs across snippets: RESOLVED via the prototype pattern —
  declare `extern fn f(...) as T`, define in a later snippet; sema
  merges the extern + definition into one symbol, call sites bind
  through the .so chain (see TODO.md §2). Bare un-declared forward
  refs still E0101 (statically typed — the signature must be declared).
- Parse+sema of the accumulated session source still runs per snippet
  (~linear in session size); only CODE emission is now incremental (see
  the per-module `.so` note below). For IMPORTED MODULES this is now
  amortized: unchanged module content parses a cached interface stub
  (`extern` headers + verbatim type decls, content-hash-keyed) instead
  of the module source — lazy cross-module resolution (see TODO.md §2).
  The stub still goes through the lowerer per compile (~30-60µs/fn);
  O(1) module loads landed 2026-12-09 as the symbol-level signature
  cache (`modsig_<hash>.sig` — synthesized extern FunDecl nodes from
  serialized signatures, skipping tree-sitter+lowering for fn decls;
  see TODO.md §2).
- Struct-layout changes are hot-restart, not hot-reload (by-value
  aggregate ABI). DETECTED as of 2026-12-05: a REPL struct redefinition
  with a changed field layout now says so explicitly ("redefinition
  changes its field layout — ... a hot restart is required", E0102); an
  identical-layout redeclaration says "remove the duplicate
  declaration". Never silently mixes layouts.
- Fn-pointer/indirect calls: RESOLVED as of 2026-12-05 — fn-typed
  globals and closure variables both dispatch through the `{ ptr, ptr }`
  callable pair (indirect call), closure literal bodies emit correct
  IR, and closure thunk names are row-stable across snippet modules.
  Documented semantic: a stored fn pointer binds the body present at
  first load — a redefined fn reached only through a stored pointer
  keeps the old body (value semantics).

**Per-module `.so` cache (2026-12-04):** the "whole-session recompile
per snippet" concern is resolved at the code level — each snippet now
compiles as its own module. `repl_stub_cutoff` (main.nz) tracks the row
boundary of the last CHAINED snippet; codegen (`repl_stub_row`) emits a
`declare` instead of a `define` for fns declared at rows < the cutoff
(the body already lives in the .so chain — the chain IS the per-module
cache, nothing prior is ever recompiled). The declare reuses the
define's exact param ABI (param_buf) and registers in
`external_decls`, so call sites skip their identical declare and
fn-pointer references still resolve through the chain. Deferred
(declaration-only) snippets advance accum_rows WITHOUT advancing the
cutoff, so their fns ride into the next executing .so verbatim (J1a
deferral untouched). Sema/typecheck keep full visibility of the
accumulated source — redefinitions (J2 versioning), structs, and
globals work unchanged; a fresh session or a resume without a restored
chain starts the cutoff at 0, so the first executing snippet rebuilds
all bodies (re-establishing the chain). Remaining linear cost: the
parse+sema walk of the accumulated source (the forward-refs item).

### J3 — Research tiering (paper-track, see research doc)

Hot-function tiering and checked fast paths for `Any` unboxing (F9): the
JIT can add the null-type-tag checks AOT must omit. This is the research
contribution, not a prerequisite for anything above.

## Risks

| Risk | Mitigation |
|---|---|
| libLLVM link bloats native driver, breaks wrap ulimit assumptions | J1b isolated behind a `--jit` build flag; dlopen libLLVM at runtime instead of linking |
| `.so` chaining explodes link time late in long sessions | batch per N snippets (J1a); cap `prev .so` count, archive older ones into one |
| Borrowck semantics differ REPL vs file mode | research doc R2 first; J0 ships with same-file semantics only |
| Frozen bootstrap rejects new main.nz code paths | all JIT code behind plain branches (no new grammar); chain gate reruns each slice |

## Decision Points Before Implementation

1. J1a vs J1b (measure J0 first; J1b only if p95 > 300 ms target).
2. Redefinition policy (J2).
3. Whether `repl` lands as `nizam repl` or a separate `nizam-jit` driver
   binary (avoids any main.nz/stage4 gating questions entirely).
