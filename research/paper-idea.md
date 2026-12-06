# Paper Idea 1 — Aliasing and Automatic Drop in a Self-Hosted Compiler

**Working title:** *Who Owns This Buffer? A Failure Study of Shallow Aliases and Automatic Drop in a Self-Hosted Compiler*

**Status:** Working research plan. The repository contains several concrete aliasing failures and partial repairs; the corpus, safety boundary, and novelty claim still need systematic validation.

**Seed idea:** [Idea 1 in `paper-ideas.md`](paper-ideas.md#idea-1--when-auto-drop-meets-aliasing-soundness-gaps-in-scope-based-ownership).

## One-sentence thesis

Scope-exit destruction is sound only when the compiler can establish that each value scheduled for destruction owns the storage its destructor will release; a type-level Copy/Move classification and syntactic move tracking do not establish that fact for shallow aggregate reads and copies.

## Abstract sketch

Compilers that combine affine ownership with automatic scope-exit destruction must keep the ownership state of a binding aligned with the ownership of the heap objects reachable through its representation. We study a self-hosted compiler in which aggregate values can be copied by value while their pointer-bearing fields continue to refer to storage owned by another value. When the destination is treated as an owner, its generated drop can free storage still reachable from the source, producing double frees, use-after-free, or invalid reads. The compiler's engineering record contains multiple instances across collection reads, record reassignment, closure capture lists, and compiler-internal string helpers, along with local fixes such as skipping drops for selected initializer syntax and manually deep-copying strings. We propose to turn this history into a reproducible failure corpus, formalize the ownership mismatch in a small calculus, and compare repairs based on explicit borrow/origin tracking, ownership-aware copy operations, and conservative drop suppression. The study asks which alias-producing operations must participate in ownership analysis, what memory-safety guarantees the current analysis can support, and what runtime, code-size, and source-complexity costs different repairs impose.

## Scope and framing

This is a study of a specific compiler invariant: **a generated destructor must only release allocations owned by the value being destroyed**. It is not a general claim that affine systems or scope-based drop are unsound, and it is not a paper about Nizam as a language.

The repo's current state changes the original pitch in `paper-ideas.md`:

- ADR 0026 documents the initial affine move and auto-drop design, but it predates the current borrower-aware work.
- ADR 0048 and `src/borrowck.nz` now implement CFG-point NLL, borrow records, origin checks, and several lifetime diagnostics. The paper must not describe the current compiler as having no borrow checker.
- The current `is_aliasing_init` rule skips auto-drop for initializers that are syntactically an index expression or dereference. This is a targeted heuristic, not a general proof of ownership or alias freedom.
- The bug log records both ownership/aliasing failures and an unrelated stale-cache double-free. The latter is explicitly an environmental cache-versioning issue and must not be counted as evidence for the ownership claim.
- Some examples concern the compiler implementation's own `String` values, while others concern user-program aggregate values. Keep those populations distinct in the analysis.

The defensible claim is therefore a **case study of an ownership-analysis blind spot and repair trade-offs**, with a formal counterexample for the relevant core calculus. Any broader soundness claim is conditional on accurately modeling all relevant Nizam operations, including unsafe pointer operations, FFI, and runtime behavior.

## Research questions

1. **Failure boundary:** Which operations can create a second reachable pointer to a heap allocation without transferring ownership, and which of them are currently treated as creating an owned value?
2. **Repair boundary:** Which repair strategy prevents the documented failure family while preserving useful value operations: loans/origin propagation, explicit move-vs-copy operations, deep-copy semantics for selected types, shared ownership, or conservative drop suppression?
3. **Cost:** How do the repairs compare in compiler complexity, diagnostics, generated code size, runtime cost, leaks, and source-level copying boilerplate?
4. **Detection:** Which corpus checks and mutation variants reliably detect each failure, and which remain invisible to the present test suite?

## Mechanism and minimal counterexample

Model a heap buffer `h` and two aggregate values `x` and `y` whose fields contain the same pointer to `h`:

```text
x owns h
y = load_or_copy(x)       // representation copied; pointer still aliases h
drop(y)                    // frees h while x remains usable
use(x)                     // use-after-free; later drop(x) may double-free
```

The problematic transition is not merely “copying a pointer.” It is the combination of (1) a copy or load that preserves an owning pointer representation, (2) analysis that marks the destination as independently owning, and (3) a destructor that frees the shared allocation. The formal model should distinguish ownership transfer, non-owning borrow, deep copy, and shared ownership instead of treating all aggregate reads as one operation.

## Evidence currently in the repository

| Case | Operation and observed failure | Current evidence/status | Analysis bucket |
|---|---|---|---|
| `strip_generic_base` | Returning the input `String` alias and then dropping it invalidated storage still owned by the caller; ASan found a double-free/use-after-free family. | Fixed by returning a fresh copy; documented in `docs/runtime-elimination-notes.md`. | Compiler-internal helper ownership; include in a separate stratum. |
| `drop_type_base` | Same input-alias return shape; drop-glue emission read freed memory and could double-free. | Fixed by returning a fresh copy; documented and visible in `src/codegen.nz`. | Compiler-internal helper ownership; include in a separate stratum. |
| Indexed/dereferenced aggregate initializer | A by-value read from a collection aliases storage still owned by the collection, while the local could receive auto-drop. | Current checker skips drops for syntactic `IndexExpr` and dereference initializers through `is_aliasing_init`; the note says this prevented a compiler-loop failure. | User-program ownership/drop elaboration; central case. |
| BorrowRecord list reassignment | By-value record reads shallow-copy `String` fields; replacing the old list frees buffers still referenced by the new list. | Diagnosed in notes; marked pending ASan confirmation there. | User-program aggregate-copy/reassignment; validation required. |
| Closure capture-list copy | A copied capture list and copied `String` elements alias the original buffers; local cleanup invalidated data used by the persistent list. | Detailed and marked fixed in `docs/runtime-elimination-notes.md`. | Compiler-internal aggregate copy; separate stratum. |
| Interned string literal | Auto-drop attempted to free interned/static storage. | Notes report failure also in the frozen builder; fix status must be checked before treating it as current evidence. | Allocation provenance / literal lifetime; adjacent failure class. |
| Stale `.mantiq_cache` metadata | Mixed-version cache entries caused a double-free during a multi-test workflow. | Explicitly identified as environmental, not codegen or ownership bug. | Exclude from ownership failure counts; possible confounder to control. |

The log's numbering is inconsistent (it mentions five cases, while later sections identify instance #6); rebuild the corpus from source evidence rather than relying on those ordinal labels. Record a reproducible input, compiler revision/build, sanitizer result, first bad operation, fix commit/revision, and whether the case affects generated programs or only compiler execution.

## Candidate repair families

Compare repairs as alternatives, and allow a hybrid if the evidence requires it:

1. **Origin/loan tracking:** Loads and projections preserve the origin of pointer-bearing fields; a value with borrowed origins cannot be destroyed as an independent owner while the original owner remains live. This connects to the existing borrow records/NLL work, but requires field-sensitive or aggregate-origin tracking beyond recognizing initializer syntax.
2. **Ownership-aware operations:** Make each aggregate operation explicitly move, borrow, or copy. A move invalidates the source; a borrow carries a loan; a copy is permitted only when the type provides a valid copy operation. This reduces ambiguity but may require language/API changes.
3. **Type-directed deep copy or shared ownership:** For selected heap-owning types, copy constructors duplicate storage or introduce a shared ownership mechanism. Measure allocation and API costs; do not assume deep copy is always semantically or economically desirable.
4. **Conservative drop suppression:** Extend the current heuristic to avoid freeing values whose ownership cannot be proved. This offers a low-complexity safety fallback but can leak; measure its precision and bound where possible.

Dynamic drop flags are a separate candidate only if they solve a demonstrated path-sensitive ownership case. A flag saying “this binding was initialized” does not by itself establish that its pointer fields are uniquely owned.

## Methodology

### A. Establish the corpus

1. Trace each reported case to a minimal source program or compiler operation and capture the exact revision, command, and output.
2. Reproduce with a clean cache and an address sanitizer where supported; keep cache-version failures in a separate control set.
3. Minimize each input while preserving the failure. Classify it as compiler-internal or generated-program behavior and as double-free, use-after-free/read, invalid free, leak, or stale alias.
4. Add negative controls: equivalent deep-copy, explicit move, immutable borrow, and non-owning literal variants where the language can express them.

### B. Formalize the safety property

Define a small typed calculus with bindings, heap locations, pointer-bearing aggregates, `load`, projection, move, borrow, assignment, scope exit, and drop. State a preservation invariant relating each live allocation to its owning binding(s). Show a minimal counterexample for shallow copy followed by independent drops, then state the preconditions under which each candidate repair restores the invariant. The calculus should model only the operations needed for the corpus; a machine-checked proof is a follow-on if the model stabilizes, not a premise of this first research phase.

### C. Compare implementations

Implement the smallest viable prototype for each repair family on the same corpus. Track:

- failure reproduction and regression results;
- compiler changes (LOC by pass, new metadata, analysis/runtime passes);
- generated binary size and runtime/allocation counts for affected workloads;
- leaks and false-positive diagnostics;
- source changes needed to express a deep copy, move, or borrow.

Use the same compiler revision, target, optimization settings, allocator, and cache state for each measurement. The existing `probes/portstress.nz` may help exercise collections but is not evidence for this bug family unless a minimized case triggers the ownership invariant.

### D. Mutation and coverage study

For each repaired corpus case, reintroduce the aliasing behavior or remove the relevant analysis rule and check whether the focused regression catches it. Report both corpus detection and broader suite behavior; do not describe a suite pass as proof of soundness.

## Threats to validity and limits

- The historical engineering log is a convenience sample of bugs, not a representative frequency sample of all Nizam programs.
- Some reports are pending confirmation or may describe fixed historical states. Reproduce them before making quantitative claims.
- Compiler-internal `String` ownership bugs can share a mechanism with generated-program bugs but have different runtime contexts; analyze and report them separately.
- The current NLL checker may reject some examples that were accepted by the frozen compiler. Every experiment must name the compiler revision and bootstrap stage.
- Sanitizers observe executed paths only. Passing ASan does not establish absence of aliasing bugs.
- Unsafe pointers, Python/native FFI, runtime functions, and external code can bypass the modeled type discipline. State the theorem boundary explicitly.
- Heuristic drop suppression may trade invalid frees for leaks; compare both outcomes rather than counting only crashes.

## Related work and positioning

- **RustBelt** gives a machine-checked safety proof for a realistic Rust subset and verifies important unsafe libraries. It is a foundational safety proof, whereas this project would study a narrower ownership/drop mismatch exposed by a real compiler implementation and compare engineering repairs. [Jung et al., POPL 2018](https://doi.org/10.1145/3158154).
- **Fractional ownership types** reason about permissions and safe deallocation, including double-free prevention. They are a relevant formal alternative for shared references; the paper should compare its representation and guarantees against the proposed origin/loan model. [Suenaga and Kobayashi, APLAS 2009](https://www.kb.is.s.u-tokyo.ac.jp/~koba/papers/aplas2009.pdf).
- **Mutable value semantics / Hylo** treats value copying and mutation as core language semantics and is relevant to the deep-copy and ownership-aware-operation alternatives. It is a design comparison, not evidence that no prior work addresses shallow copies. [Hylo research and publications](https://hylo-lang.org/).

The novelty claim should remain modest until a fuller literature review is complete. The likely contribution is the combined failure corpus, the explicit distinction between compiler-internal and generated-program aliasing, and a measured comparison of repairs—not the claim that shallow aliasing or double-free has not been studied before.

## Repository anchors

- `research/paper-ideas.md` — initial Idea 1 and design-fact digest.
- `docs/decisions/0026-ownership-and-borrowck.md` — original affine ownership and auto-drop design; historical context.
- `docs/decisions/0048-cfg-point-liveness-and-advanced-lifetimes.md` — current direction/status for CFG NLL and lifetimes.
- `src/borrowck.nz` — `is_aliasing_init`, scope-exit drop selection, return-path drop selection, and borrow tracking.
- `src/codegen.nz` — drop emission and compiler helper code.
- `docs/runtime-elimination-notes.md` — historical incident log; confirm each case independently.
- `src/tests/test_borrowck.nz`, `src/tests/test_nll_borrowck.nz`, `src/tests/test_cfg_loops_nll.nz`, `src/tests/test_cfg_branch_disjoint.nz` — existing borrow checker coverage; not a substitute for a new minimized aliasing corpus.

## Immediate next steps

1. Build a reproducibility table for every candidate incident, beginning with the indexed/dereferenced initializer, BorrowRecord reassignment, and closure capture-list copy.
2. Check the present behavior of string literals and all historical cases under the current compiler and sanitizer.
3. Write the calculus and its smallest counterexample before expanding the related-work section.
4. Decide whether the first paper should report only confirmed cases or also include compiler-internal bugs as a clearly separated second stratum.
