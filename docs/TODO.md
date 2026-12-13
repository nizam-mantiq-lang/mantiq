# TODO — Known Gaps & Improvements

Working list of known limitations and quality improvements. Items are
ordered by impact. Landed items move to the bottom changelog.

## 1. Error reporting (wrong-error-class bugs)

These produce misleading errors or invalid IR instead of clean
diagnostics. Found via `probes/p33c.nz` and the self-JIT work.

- [x] **"wasm32 List[i64] runtime reads are wrong" — MISDIAGNOSIS,
  closed 2026-12-03**: the compiler's wasm32 List indexing was always
  CORRECT (IR: extractvalue 0 + GEP i64 + load — verified). The wrong
  outputs came from the PROBE programs' printf format strings: `%ld`
  is 32-bit on wasm32 (ILP32), so each i64 variadic arg desyncs the
  stream (repro: `printf("%ld %ld %ld\n", 1L, 2L, 3L)` → wasm prints
  `1 0 2`; `%lld` prints `1 2 3`). With `%lld` + `to i64` casts the
  canary produces IDENTICAL output native and wasm32-wasi
  (`canary: r1=89 r2=147 v=49 s=hello sb=10`). The release workflow's
  wasm leg is now a HARD output gate (was: build-only + advisory run).
  LESSON: on wasm32, printf i64/usize args need %lld and explicit
  i64 casts.

- [x] **Implicit String→cstr coercion passed the struct address**
  (FOUND + FIXED 2026-12-03): `sb.append(s)` where `s as String` and
  append expects cstr appended GARBAGE (the String struct's own bytes
  — pointer bytes → strlen nondeterministic 4/5). Explicit
  `s.data to cstr` was the workaround.
  ROOT CAUSE (codegen emit_call_expr arg loop): a String-typed arg is
  a `{ ptr, i64, i64 }` struct value; with no expected-param check the
  arg was spilled byval (alloca+store) and the callee received the
  struct ADDRESS — strlen then read the .data pointer's own bytes.
  Two gaps: (1) the callee's sema Function type has EMPTY param_types
  for method calls, so codegen couldn't see the cstr param; (2) the
  expected-param type map is keyed by the BARE method name at call
  sites (`append#0`) but the MANGLED name at def sites
  (`StringBuilder_append#1`, self = index 0).
  FIX (src/codegen.nz): for MemberExpr callees re-look-up
  `type_aliases["<mangled>#<a_idx+1>"]`; when the expected param is
  cstr/sema-CStr or a bare ptr while the arg is a String struct, emit
  `extractvalue ..., 0` (the .data pointer) instead of the byval
  spill. Method + direct call positions both covered. Bare-ptr
  fallback is safe: sema rejects String→ptr[T], so a String arg at a
  bare-ptr param can only be cstr. Suite 50/50, canary exact,
  fmt idempotent.

- [x] **Native link: `|| clang` fallback has shifted arguments** (found
  2026-12-02 in the release CI): the last element of the link chain
  (main.nz ~1263) feeds clang misaligned args — output file treated as
  input (`clang: error: no such file or directory: 'nizam'`,
  `' -ltree-sitter-mantiq'` as a filename). Masked whenever `zig cc`
  (first choice) is present, which is why local builds never hit it.
  Also: clang <15 cannot consume the emitted `.ll` at all (`ptr`
  opaque-pointer types rejected; clang 14 on ubuntu-22.04 fails with
  `expected type`) — the release workflow installs zig 0.14.1 for the
  link. gcc cannot read `.ll` either. FIX (2026-12-04, pending gate):
  the lib-dir sprintf arg lists passed 24 args for 21 placeholders
  (one extra `lib_dir` per `||` segment, so the third segment
  shifted); verified by placeholder/arg count scan over every cmd_buf
  sprintf and by forcing the zig→gcc→clang fallback locally (zig
  shimmed to fail, gcc can't read `.ll`, clang 23 links and the binary
  runs). The committed SEED binary still carries the old baked args —
  masked there too because CI installs zig for the link.

- [x] **Fn-type param mismatch not checked at sema** (p33c, FIXED
  2026-12-04): typecheck.nz Function-callee arg loop now validates
  every argument: literal args are skipped (NumberLiteral pinning
  would masquerade), otherwise the inferred kind must be
  Function/Closure/Unknown/Error — anything else emits E0308
  ("argument N of 'f' expects a function of type ..., got ...")
  pointing at the exact arg. `apply_op(14, 21)` now fails cleanly at
  sema instead of `store { ptr, ptr } 14, ...` invalid IR. The p33c
  probe file was rewritten to actually test first-class fn passing
  (dbl(21) → r=42, verified).

- [x] **Inline `if cond: a else: b` inside variadic printf args** —
  VERIFIED WORKING 2026-12-04 (fixed as a side effect of earlier
  sema/codegen changes): `printf("v=%lld\n", (cond ? 1 : 2))`-style
  inline conditionals in variadic args emit valid IR (`val=1`). Closed
  without new code.

- [x] **Hex literal edge cases** (FIXED 2026-12-04): hex literals were
  mis-lexed — the grammar's `number` rule was decimal-only, so
  `0xFF` lexed as `0` + identifier `xFF` → E0101 "undeclared
  variable" (misleading). Fix, four layers:
  grammar.js `number` → `/0[xX][0-9a-fA-F]+|\d+(\.\d+)?/` (hex first),
  parser regenerated (CLI 0.27.0, ABI 15); `lower_number` detects the
  0x prefix and stores a bit-faithful u64 via `strtoull` base 16 into
  new `i64_val`/`has_i64` fields on NumberLiteralData (f64 `val` still
  carries the float view — strtod handles hex per C99); codegen's int
  emit path uses `i64_val` when `has_i64` (the old path went f64 →
  `%lld`, which corrupts above 2^53 and cannot represent 2^63..2^64-1
  as i64); two's-complement for values ≥ 2^63. Verified:
  `0xFF`=255, `0xDEADBEEF` as u32=3735928559, `0x7FFFFFFFFFFFFFFF`,
  `0xFFFFFFFFFFFFFFFF` as u64=18446744073709551615 / as i64=-1,
  hex arithmetic (`0x10 + 0xF`=31). Unpinned literals still default
  to i32 (pre-existing).
- [x] **One-line fn body** (`fn f(v as i32) as i32: return v+5`, FIXED
  2026-12-04): the grammar only allowed `: block_body` (newline+indent)
  or `=> expr`, so a same-line `: stmt` silently produced an EMPTY
  function body and sema reported the misleading "missing return
  statement in function 'f'". Fix: `named_function`/`anonymous_function`
  now accept `: choice($.block_body, $.statement)` (same pattern as
  `if_stmt`); `lower_fun_decl` synthesizes a single-statement block for
  the body (void fns + plain statements flow the normal block path);
  `lower_fun_expr` keeps expression semantics (`return e` unwraps to
  its expression — closure block bodies don't auto-return a value).
  Verified: `fn add(a,b) as i32: return a + b` → 5; void one-liners
  (`fn beep(): printf(...)`); `fn notify(msg as String): printf(...,
  msg.data to cstr)`; closure one-liner `fn(x as i32) as i32: x + 1`.
  Found + fixed alongside: **string literal at a String-typed param**
  passed the raw rodata char* while the callee loads a
  { ptr, len, cap } struct from it (garbage .data → segfault) —
  `notify("hi")` crashed while `notify(s)` worked. Call-arg emit now
  materializes an owned String struct for literals at String params
  (same clone+insertvalue+spill as String VarDecl init).

- [x] **REPL blank-line delimiter vs fn bodies with internal blank
  lines** (FIXED 2026-12-04): a blank line cut the snippet mid-body —
  the header snippet `fn f():` alone surfaced a cryptic E0101
  "undeclared variable" AT THE HEADER ITSELF (parser error-recovery on
  the empty body), and the following indented lines arrived as orphan
  fragments. Two fixes: (1) sema — an UNANNOTATED fn whose body
  contains `return <value>` stayed Void while codegen emitted
  `ret <T>`, invalid IR even in plain files ("value doesn't match
  function result type 'void'"); FunDecl now infers the return type
  from the body, mirroring the existing ClosureExpr branch. (2) REPL —
  a blank line whose snippet ends with an open block header (last
  non-blank line ends with `:`) is ABSORBED instead of cutting, so fn
  bodies may contain blank lines (the parser accepts them); a blank
  line after the body still runs the snippet. Note printed once per
  session. Verified: header+blank+body+blank+`f()` compiles and runs;
  normal blank-run delimiter unchanged.

- [x] **Missing-import silent zeros** (FIXED 2026-12-04): calling a
  stdlib fn (e.g. `String.make`) without the import once compiled and
  returned a zero value (`len=0 data=(null)`); now every shape fails
  loudly, and the last confusing error CLASS is fixed too. Semantics
  discovered: codegen maps any `<recv>.<m>()` member call to the LLVM
  symbol `@<RecvType>_<m>` — defined only when (a) it is a prelude
  builtin (ALL List/Dict/Channel table methods are — no import needed)
  or (b) the defining std module is imported (its decls merge into the
  program). String call-methods are ALL import-gated (`s.upper()`
  without `import std.string` died on an undefined-symbol link error).
  Now sema reports the real cause at the call site:
  - String receivers (incl. bare `String.make(...)`, whose receiver
    resolves through the decl-less builtin Struct marker) without
    `import std.string`: `E0315 unknown method 'String.upper'` +
    explanation (`from std.string import <method>` does not import
    methods — the from-import form already fails with E0104 at the
    import itself).
  - Out-of-table members on List/Dict/DictItems/Channel receivers when
    no std module is loaded: `E0315 unknown method 'List.frobnicate'`.
  - Suppressed (no false positives) by: any loaded std module; a
    USER symbol of the same name in scope (builtin decl-less globals
    like `make`/`printf` do NOT suppress); PyObject receivers (dynamic).
  - User-struct methods are untouched — they resolve via the MemberExpr
    branch, and `coll_handled`'s chain-level else covers them.
  Found + fixed alongside: **`return "<literal>"` from a
  String-returning fn** emitted `ret { ptr, len, cap } <rodata-ptr>`
  ("value doesn't match" IR error; pre-existing — the inferred type of
  a StringLiteral is String, so emit_return's raw-ptr check skipped it).
  emit_return now materializes an owned String (clone + insertvalue
  with the real len), mirroring the String-typed param fix in
  `4eab145`. `p.info()` on `struct Point` now runs.
  Verified: with `import std.string` everything works; without it,
  clean E0315 at the call; prelude methods (`l.append`, `d.has`,
  `l.length`, `l.pop`, ...) unaffected; earlier probes
  (one-line bodies, string-literal params, REPL blank absorb)
  all still pass.

- [x] **Member-access type inference hijacks some field names to String**
  (FIXED 2026-12-09): `get_struct_field_type` consulted ONLY its
  heuristic name table (x/y/z/w special-cased) and defaulted every
  other field to String — `Pt(n = 5)` then `print(p.n)` emitted
  `extractvalue { ptr, i64, i64 } <i64>` (invalid IR). It now consults
  the registered `__ft_<struct>.<field>` declaration types FIRST and
  was moved into the `LLVMCodegen` struct (it sat before the struct
  declaration, so the method never mangled and callers were
  undefined). Verified: n/m/a/foo/s fields all infer correctly
  (hello/5/7/3), coordinate fields unchanged.

## 2. JIT / hot-reload gaps (Flutter-style UI target)

Documented in `docs/jit-design.md` (self-JIT addendum). In order:

- [x] **Per-module `.so` cache** (DONE 2026-12-04): each snippet
  compiles as its own module — `repl_stub_cutoff` (main.nz) tracks the
  last chained snippet's row; codegen emits `declare` instead of
  `define` for fns from prior chained snippets (bodies live in the
  `.so` chain — the chain IS the cache; nothing prior is recompiled).
  Deferred snippets' fns still ride into the next executing `.so`
  (J1a untouched); sema keeps full visibility, so redefinitions,
  structs, and globals work unchanged. Verified: stubbed declares
  byte-exact vs the define ABI; cross-snippet calls, methods, mutable
  globals, hot reload, resume, and JITERR-retry all correct. Remaining
  linear cost: the parse+sema walk (the forward-refs item below).
- [x] **Forward refs across snippets** (DONE 2026-12-04, prototype
  pattern): a fn body can now reference a fn defined in a LATER
  snippet by forward-declaring it — `extern fn on_event(e as i64) as
  i64` — and defining it later. sema's declare_pass merges an extern
  declaration + a matching definition of the same name into one symbol
  (the definition's node replaces the extern's; no versioning, no
  E0102); the version registry anchors at the extern's row so
  references written between the extern and the definition resolve to
  this version, and later redefinitions still version normally. Two
  codegen enablers: (a) `emit_fun_decl` registers `defined_functions`
  only AFTER the extern-handling block — previously Pass 1.5's extern
  emission claimed the name in `defined_functions`, suppressing the
  real definition's define (undefined reference at link); (b) the
  redundant extern declare + define coexist legally and the declare
  filter drops the declare when a define exists. Verified: file mode
  `extern`+definition → `h=6`; REPL: handler defined two snippets
  before its callee compiles and executes (`A h3=6`), and a later
  redefinition keeps old-row code on v0 while new-row code binds
  `.r1` (`B h3=6 direct=30`). Bare un-declared forward refs still
  E0101 — statically typed, the signature must come from somewhere.
- [x] **Struct-layout changes = hot restart** (DONE 2026-12-05). Struct
  redefinitions never silently mixed layouts (duplicate struct
  declaration, E0102) but the message didn't say why it matters. sema
  now compares the previous declaration's field layout (names + type
  annots + order, via `sema_struct_layouts_match` in sema.nz) in the
  REPL global scope: a DIFFERENT layout reports "redefinition changes
  its field layout — layout changes alter the by-value ABI, so a hot
  restart is required"; an IDENTICAL layout reports "redeclared with an
  identical field layout — remove the duplicate declaration" (still an
  error — codegen would double-emit `%name = type`). File mode keeps
  the plain E0102. Verified: added-field and type-only changes →
  restart message; identical redeclaration → remove-duplicate message.
- [x] **Fn-pointer/indirect calls bind at first load** (DONE 2026-12-05).
  Three codegen defects found and fixed, plus one semantic documented:
  (a) a call through a fn-typed GLOBAL variable went to the direct-call
  tail — `declare i64 @g(i64)` + `call i64 @g(...)` — colliding with
  the `@g = global` definition in the same module; the indirect-call
  dispatch (`is_closure_call`) only consulted var_slots (locals), so
  fn-typed globals now also dispatch indirect (load the `{ ptr, ptr }`
  callable pair, call through it). (b) A closure literal whose body is
  a bare `return <expr>` (single-line closure) emitted `ret i64 void`
  — emit_expr has no ReturnStmt branch; the value is now unwrapped
  before emission. (c) A closure with a block body emitted its returns
  with the ENCLOSING function's `current_return_type` (e.g. main's i32,
  truncating an i64 closure) — emit_closure_expr now sets/restores it
  around the outlined body. (d) Closure thunk names were per-compile
  (`__closure_1` in every snippet module) — the .so chain kept the
  first definition and later globals silently bound to the wrong body;
  names are now row-stable (`__closure_r<row>_<n>`, idempotent for
  deferred-snippet re-emission). Semantic (documented, not changed): a
  stored fn pointer binds the body present at first load — a redefined
  fn reached only through a stored pointer keeps the old body (value
  semantics; the direct call binds the new version). Verified: REPL
  `g(5)` indirect through a fn-typed global; closure vars with
  bare-return and block bodies across snippets (v1 10, v2 15, v3 105);
  redefinition semantics (`g(5)=10 direct=50`).
- [x] **Lazy cross-module resolution (interface-stub fast path)** (DONE
  2026-12-05): imported modules were re-parsed+sema'd+codegen'd on EVERY
  snippet (10-module/6K-line framework: sema ~130ms per snippet, all
  module fn bodies re-emitted as defines into every .ll). Now: when the
  REPL `.so` chain is live (`repl_stub_cutoff > 0` — an executing
  snippet has committed, so module bodies are resolvable from a
  dlopen'd `.so`), the FIRST full load of each module generates an
  interface stub — `extern fn` headers + verbatim struct/enum/union/
  interface/import decls — validated by re-parse (decl count preserved,
  every struct's field layout matches the original via
  `sema_struct_layouts_match`), and cached under
  `$HOME/.cache/nizam/modiface_<content-hash>.nz`. Later compiles of
  UNCHANGED content parse the stub instead (changed content hashes
  differently → full load, i.e. today's behavior; the stub-path flags
  gate on `set_sema_iface_mode(repl_stub_cutoff > 0)` per compile, so
  fresh sessions and resume-without-chain fully load until the first
  commit). Enabler (tools/clangshim): `sweep_dead_erased` skipped for
  `-shared` outputs — a shared library's defines are its interface (the
  chain dlopens each `.so` and later `.so`s reference earlier ones'
  symbols; the sweep's unreachable-from-main policy silently stripped
  every module fn that earlier snippets hadn't called, so stub declares
  JITERR'd). Measured (10-module framework): steady-state sema 128→70ms,
  codegen 61→28ms, results byte-identical (`I1 r=3, I2 r=5`); .ll shows
  0 defines / 2000 declares for stubbed modules. Remaining linear cost
  is the LOWERER's per-fn cost (~30-60µs/fn — an extern fn lowers nearly
  as expensively as a fn with a body), not sema itself: dropping to
  O(1) module loads wants symbol-level caching (synthesize extern
  FunDecl nodes from a serialized signature cache, skipping
  tree-sitter+lowering entirely) — follow-up. Stub generation aborts
  conservatively (module keeps full-loading) on: one-line fns, multi-row
  fn signatures, `public`/`private`-modified fns, async fns, generic
  fns/structs, module-level VarDecls, macros, classes.

- [x] **Symbol-level signature cache** (DONE 2026-12-09): the interface-stub
  fast path still paid the lowerer's per-fn cost (~30-60us/fn) on every
  snippet. The first full load now also writes `modsig_<content-hash>.sig`
  (decl sequence + serialized fn signatures); on a hit the types-only text
  is lowered and FunDecl nodes are SYNTHESIZED from the signatures, skipping
  tree-sitter+lowering for every fn. Round-trip validated at write time
  (decl count, kinds, fn names/param counts, struct layouts); any parse
  failure falls back to the stub path, then to full load. Verified: fresh
  populate + SIG HIT sessions byte-identical for struct-typed and
  List[i64]-generic signatures (7/3/14/3); content change invalidates;
  truncated sig file falls back to STUB HIT. Two pre-existing stub bugs
  fixed en route: (a) decl slices used inclusive end rows, so a struct
  followed by a fn absorbed the fn's header line (end-exclusive span
  clamp `sema_iface_decl_slice`); (b) stub validation compared struct
  names by data POINTER, always failing for non-interned names (strcmp).
  Env-gated trace: NIZAM_IFACE_DEBUG=1. Measured (80-fn module, 8
  executing snippets, wall time): full load 1.53s, stub path 1.41s,
  signature path 1.30s (sig generation 1.43s) — the eliminated per-fn
  lowering grows with module size.

## 3. Distribution prerequisites (before apt/pacman packages)

- [x] **Installed-`std` fallback in import resolution** (DONE 2026-12-02):
  sema now falls back to `NIZAM_STD_PATH` env, then
  `<compiler_lib_dir()>` (the root containing `std/`, e.g.
  `/usr/lib/mantiq`) when no project-local `std/` is found. Verified:
  compiles + runs from a neutral dir against a fake install
  (`~/.local/lib/mantiq`), both env and lib-dir paths.
- [x] **`runtime.c` dropped from the lib-dir probe** (DONE 2026-12-02):
  Milestone D removed runtime.c from the repo but every
  `compiler_lib_dir()` probe still required it — all probes failed
  (packaging blocker). Now keys on `tree_sitter_helper.c` +
  `libtree-sitter-mantiq.so`; packages ship a precompiled
  `tree_sitter_helper.o` (link prefers it; no tree-sitter headers
  needed at user compile time).
- [x] **`nizam version` stamping** (DONE 2026-12-04): `src/version.nz`
  holds `NIZAM_VERSION` as the single constant; `main.nz` imports it
  for `nizam version` + the usage banner; release.yml stamps it from
  the tag (`s/…/${GITHUB_REF_NAME#v}/`) before the self-host build —
  no `-D` define mechanism needed. Verified: `nizam version` →
  `v0.1.0`, banner → `v0.1.0`, stamp sed → `v9.9.9-test`.

## 3a. Release workflow status (v0.2.0 GREEN, 2026-12-06)

- [x] **v0.2.0 released**: run 47587438429, all 4 jobs green; seed
  advanced to the gen2 build (`bootstrap: seed from v0.2.0`), so the
  next release bootstraps from a current-generation seed.
  Packaging bugs fixed along the way (each found via CI):
  - checkout `path: mantiq` (steps `cd` into it)
  - SONAME on `libtree-sitter-mantiq.so` — without it zig cc bakes the
    absolute link-time path into NEEDED; RUNPATH can't redirect.
    **Regressed in 4eab145** (the regenerated .so lost the SONAME) and
    re-fixed for v0.2.0; the workflow now re-asserts the SONAME
    idempotently AND hard-fails if the final binary's NEEDED is
    absolute
  - zig shim: native `zig cc` defaults to `-mcpu=native` (AVX2 SIGILL
    on older hosts) — link now cross-targets
    `x86_64-linux-gnu.2.17` (baseline CPU, glibc 2.17)
  - nfpm trailing-slash dir srcs flatten — explicit contents
  - runner clang 14 rejects opaque-pointer `.ll`; gcc can't read IR at
    all → link with `zig cc` (zig 0.14.1 fetched directly;
    mlugg/setup-zig 404s)
  - `patchelf --set-rpath '$ORIGIN:$ORIGIN/../lib/mantiq'` after build
  - old-seed bootstrap fragility: the committed seed may be a release
    cycle behind master's sources (v0.1.0 seed vs v0.2.0 source hit
    the §2.2 cross-file extern merge and the version.nz aggregate
    String global) — the workflow now builds TWO generations
    (seed → gen1 → gen2), gates gen1 with a native canary, packages
    gen2 (built by the compiler it ships) with a version-stamp check,
    and commits gen2 back as the next seed
  - nfpm version hardcoded → stamped from the tag in CI
- [x] **Stale v0.2.0 release assets** (VERIFIED CLEAN 2026-12-13): the
  v0.2.0 GitHub Release now carries ONLY correctly-stamped 0.2.0
  assets (nizam_0.2.0_amd64.deb, nizam-0.2.0-1.x86_64.rpm,
  nizam-0.2.0-1-x86_64.pkg.tar.zst, nizam-0.2.0-linux-x86_64.tar.gz) —
  the mis-stamped 0.1.0-named packages from the failed first run are
  gone (cleaned up / replaced by the later SONAME-fix rerun).
  Verified via `gh release view v0.2.0 --json assets`.
- [ ] **AUR push** (one-time, manual): PKGBUILD ready in
  `packaging/aur/PKGBUILD` — needs an AUR account; commands in the
  file header.
- [x] **apt repo recipe** (DONE 2026-12-03): workflow job builds
  pool/ + dists/stable (dpkg-scanpackages + apt-ftparchive Release)
  and pushes to the gh-pages branch (peaceiris action). Package
  metadata verified on the branch. Users:
  `deb [trusted=yes arch=amd64] https://nizam-mantiq-lang.github.io/mantiq stable main`
  Pages serving ENABLED 2026-12-03 (all URLs 200; deb sha256 matches
  the Packages entry). Unsigned repo — add a GPG secret later.
- [x] **canaries in the release workflow** (DONE 2026-12-03, green):
  `probes/canary.nz` — native run hard-gated to the exact expected
  output (`canary: r1=89 r2=147 v=49 s=hello sb=10`); wasm32 leg
  now a HARD output gate (identical output native and wasm32-wasi,
  run 47132072303).

---

## Landed

- 2026-12-01 — Self-JIT feasibility (`0594729`, `2f8a552`): REPL import
  resolution, aggregate runtime-init lift, repl_mode gate; demo + docs.
- 2026-12-01 — J2 slice 3 (`45223da`, `2c27059`): RSS recycle +
  WASI setrlimit shim.
