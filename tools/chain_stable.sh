#!/usr/bin/env bash
# Milestone D pivot: SINGLE-STAGE runtime unlink.
#   The TU now defines its full mantiq surface in Nizam (main.nz ports +
#   TU-local ast_alloc/box32/intern_string/page_alloc/page_free), so the OLD
#   builder's baked d_argv still lists runtime.c on the link line, but the
#   linker never PULLS runtime.o (no undefined symbol it can satisfy) and all
#   runtime.c defs are weak as a collision safety net. Output: fixed7 built
#   in one shot, zero runtime code inside.
#   Gate: nm-sweep fixed7 for undefined mantiq symbols, then the FULL
#   suite (TEST_FILES array) with a FRESH journal (rt_nolink.state), then
#   the SELF-HOST check: fixed7 rebuilds src/main.nz and the rebuilt
#   compiler must build+run src/tests/selfhost_probe.mq (Dict runtime +
#   std/string.nz). Catches compilers that pass the suite as user programs
#   but cannot rebuild themselves (#21/#22 class).
#   Promote: only if the full suite AND the self-host check pass.
set -u
ROOT=/home/red-x/code/nizam-lang/mantiq
TOOLS=/home/red-x/.local/share/nizam-tools
LOG=$TOOLS/rtunlink.log
# BUILDER is the current promoted compiler. The old Nov 19
# nizam-self-promoted can no longer compile the new sources (it leaves a
# stray module-level getelementptr for version.nz's aggregate String
# global) — the chain advances one generation each round. nizam-new
# inherited the baked link line (runtime.c listed, never pulled), so the
# runtime-unlink verification below still holds.
BUILDER=$TOOLS/nizam-new
BIN=$TOOLS/nizam-new-fixed7
WRAP=$TOOLS/nizam-new-wrap
STATE=$TOOLS/rt_nolink.state
BIGLOG=$TOOLS/rt_nolink_suite.log
: > "$LOG"
log() { echo "[$(date +%H:%M:%S)] $*" >> "$LOG"; }
log "=== rtunlink chain (single-stage) start ==="

cd "$ROOT" || exit 1
export PATH="$TOOLS/clangshim:${PATH}"
export CPATH="${CPATH:+${CPATH}:}$HOME/.local/lib/mantiq/include"
export LD_LIBRARY_PATH="$ROOT:${LD_LIBRARY_PATH-}"
ulimit -s unlimited 2>/dev/null || true

# ── Single stage: old builder compiles the new sources -> fixed7 ──
log "stage: builder=$BUILDER -> $BIN (runtime.c on link line, expected unpulled)"
rm -f /tmp/*.ll /tmp/*.o /tmp/*.log 2>/dev/null
timeout 7200 "$BUILDER" build src/main.nz -o "$BIN" --release --no-cache --lib-dir "$PWD" \
    > "$TOOLS/selfbuild50.log" 2>&1
RC=$?
echo "rc=$RC" >> "$TOOLS/selfbuild50.log"
log "stage rc=$RC"
if [ $RC -ne 0 ]; then
    sed 's/\x1b\[[0-9;]*m//g' "$TOOLS/selfbuild50.log" | tail -15 >> "$LOG"
    log "FATAL: build failed"
    exit 1
fi
ls -la "$BIN" | awk '{print "fixed7 bin:", $5, $9}' >> "$LOG"

# ── verify runtime.o was NOT pulled (no mantiq code from runtime.c) ──
RTDEFS=$(nm --defined-only "$BIN" 2>/dev/null | grep -cE " T (mantiq_|__mantiq_)" )
log "runtime-class T-symbols defined in fixed7: $RTDEFS"
UNDEF=$(nm -u "$BIN" 2>/dev/null | grep -E "mantiq|__nizam" | grep -vE "ts_|nizam_get_terminal|nizam_set_target|nizam_get_target|compiler_lib_dir|set_compiler_lib_dir" | head -20)
if [ -n "$UNDEF" ]; then
    echo "$UNDEF" >> "$LOG"
    log "WARN: fixed7 has undefined mantiq symbols (see above)"
else
    log "nm sweep: no undefined mantiq symbols in fixed7"
fi
log "ldd runtime refs: $(ldd "$BIN" 2>/dev/null | grep -c "runtime") (expect 0)"

# ── quick gate with fixed7 ──
export NIZAM_NEW_BIN="$BIN"
rm -rf "$ROOT/.mantiq_cache"
timeout 600 "$WRAP" build "$ROOT/src/tests/test_std.nz" -o /tmp/rtu_std.bin --lib-dir "$ROOT" \
    > "$TOOLS/rtu_std.build" 2>&1
BRC=$?
if [ $BRC -ne 0 ]; then
    sed 's/\x1b\[[0-9;]*m//g' "$TOOLS/rtu_std.build" | tail -8 >> "$LOG"
    log "FATAL: test_std gate BUILD failed (rc=$BRC)"
    exit 1
fi
timeout 120 /tmp/rtu_std.bin > "$TOOLS/rtu_std.run" 2>&1
RRC=$?
if [ $RRC -ne 0 ]; then
    tail -6 "$TOOLS/rtu_std.run" >> "$LOG"
    log "FATAL: test_std gate RUN failed (rc=$RRC)"
    exit 1
fi
log "gate test_std PASS (fixed7 binary, no runtime.c)"

# ── Full suite with FRESH journal ──
rm -f "$STATE"
: > "$BIGLOG"
echo "=== RT-UNLINK SUITE RUN $(date) ===" >> "$BIGLOG"

TEST_FILES=(
    "src/tests/test_types.nz" "src/tests/test_abi.nz" "src/tests/test_std.nz"
    "src/tests/test_list_methods.nz" "src/tests/test_string_methods.nz"
    "src/tests/test_magic.nz" "src/tests/test_ast.nz" "src/tests/test_error.nz"
    "src/tests/test_macro.nz" "src/tests/test_sema.nz" "src/tests/test_borrowck.nz"
    "src/tests/test_ffi.nz" "src/tests/test_lower.nz" "src/tests/test_traverse.nz"
    "src/tests/test_utils.nz" "src/tests/test_codegen.nz"
    "src/tests/test_tagged_imports_and_options.nz" "src/tests/test_multifile_error.nz"
    "src/tests/test_match.nz" "src/tests/test_enum_payload_and_match.nz"
    "src/tests/test_expr_body_and_generics.nz" "src/tests/test_lifetimes_and_pointers.nz"
    "src/tests/test_systems_and_type_intrinsics.nz" "src/tests/test_for_loops_and_concurrency.nz"
    "src/tests/test_context_managers_and_with.nz" "src/tests/test_try_catch_raise_result.nz"
    "src/tests/test_param_block.nz" "src/tests/test_extended_types.nz"
    "src/tests/test_import_tags_and_link.nz" "src/tests/test_quantum_dce.nz"
    "src/tests/test_macro_expansion.nz" "src/tests/test_nll_borrowck.nz"
    "src/tests/test_interfaces_and_classes.mq" "src/tests/test_oop_override_final_access.mq"
    "src/tests/test_reflection_downcast.mq" "src/tests/test_color_literals.mq"
    "src/tests/test_list_comprehensions.mq" "src/tests/test_string_interpolation.mq"
    "src/tests/test_spread_operator.mq" "src/tests/test_async_concurrency.mq"
    "src/tests/test_channels_actors.mq" "src/tests/test_closures_lambdas.mq"
    "src/tests/test_statement_temporaries.nz" "src/tests/test_recursive_drop_glue.nz"
    "src/tests/test_multiline_delimiters.nz" "src/tests/test_dict_methods.nz"
    "src/tests/test_set_methods.nz" "src/tests/test_tuple_methods.nz"
    "src/tests/test_bytes_methods.nz" "src/tests/test_allocator_suite.nz"
    "src/tests/test_method_chains.nz"
    "src/tests/test_mantiq_oop_regressions.mq" "src/tests/test_mantiq_dict_regressions.mq"
    "src/tests/test_std_sys.nz"
    "src/tests/test_command.nz"
)

PASSED=0; FAILED=0
for test_file in "${TEST_FILES[@]}"; do
    test_path="$ROOT/$test_file"
    test_name="$(basename "$test_file" | sed 's/\.[^.]*$//')"
    bin_path="/tmp/rtu_${test_name}"
    if grep -qx "PASS  $test_file" "$STATE"; then
        echo "[SKIP-PASSED] $test_file" >> "$BIGLOG"
        PASSED=$((PASSED+1)); continue
    fi
    echo "[BUILDING] $test_file" >> "$BIGLOG"
    log "building $test_file"  # serial: parallel attempt thrashed the HDD (PSI io full ~40%)
    if timeout 600 "$WRAP" build "$test_path" -o "$bin_path" --lib-dir "$ROOT" \
        > "$TOOLS/rtu_${test_name}.build" 2>&1; then
        echo "[RUNNING] $bin_path" >> "$BIGLOG"
        if timeout 120 "$bin_path" > "$TOOLS/rtu_${test_name}.run" 2>&1; then
            echo "[SUCCESS] $test_file PASSED!" >> "$BIGLOG"
            echo "PASS  $test_file" >> "$STATE"
            PASSED=$((PASSED+1))
        else
            echo "[FAILED] Execution failed for $test_file!" >> "$BIGLOG"
            tail -3 "$TOOLS/rtu_${test_name}.run" >> "$BIGLOG"
            echo "FAIL  $test_file" >> "$STATE"
            FAILED=$((FAILED+1))
        fi
    else
        echo "[FAILED] Compilation failed for $test_file!" >> "$BIGLOG"
        sed 's/\x1b\[[0-9;]*m//g' "$TOOLS/rtu_${test_name}.build" | tail -6 >> "$BIGLOG"
        echo "FAIL  $test_file" >> "$STATE"
        FAILED=$((FAILED+1))
    fi
    echo "" >> "$BIGLOG"
done

# ── Self-host regression gate ────────────────────────────────────────────────
# The suite runs on fixed7 as USER programs, so it cannot see a self-hosting
# regression: a compiler that mis-compiles ITS OWN source passes the suite
# but dies on the next rebuild (#21/#22 class — the #19/#22 Any-boxing/unbox
# codegen corrupted global assignments and String_append only when building
# main.nz). Rebuild the compiler with itself; the result must still build
# and run src/tests/selfhost_probe.mq (Dict runtime + std/string.nz
# compilation). Gates the promotion via FAILED.
log "self-host check: fixed7 rebuilds src/main.nz (promotion gate)"
rm -rf "$ROOT/.mantiq_cache"
SH_BIN=$TOOLS/nizam-selfhost-test
if timeout 1800 "$WRAP" build "$ROOT/src/main.nz" -o "$SH_BIN" --release --no-cache --lib-dir "$ROOT" \
    > "$TOOLS/selfhost_test.build" 2>&1; then
    log "self-host build OK ($(stat -c%s "$SH_BIN" 2>/dev/null || echo '?') bytes)"
    if timeout 300 "$SH_BIN" build "$ROOT/src/tests/selfhost_probe.mq" -o /tmp/rtu_selfhost_probe --lib-dir "$ROOT" \
        > "$TOOLS/selfhost_probe.build" 2>&1 && timeout 60 /tmp/rtu_selfhost_probe > "$TOOLS/selfhost_probe.run" 2>&1; then
        log "self-host probe PASS (rebuilt compiler emits Dict/string runtime)"
    else
        log "FATAL: self-host probe FAILED (rebuilt compiler drops runtime fns or miscompiles string.nz)"
        sed 's/\x1b\[[0-9;]*m//g' "$TOOLS/selfhost_probe.build" 2>/dev/null | tail -4 >> "$LOG"
        tail -3 "$TOOLS/selfhost_probe.run" 2>/dev/null >> "$LOG"
        FAILED=$((FAILED+1))
    fi
else
    log "FATAL: self-host BUILD failed (fixed7 cannot rebuild the compiler source)"
    sed 's/\x1b\[[0-9;]*m//g' "$TOOLS/selfhost_test.build" | tail -6 >> "$LOG"
    FAILED=$((FAILED+1))
fi

log "suite tally: $PASSED passed, $FAILED failed (of ${#TEST_FILES[@]}; FAILED includes the self-host gate)"
grep -a "\[FAILED\]" "$BIGLOG" | head -10 | while read -r l; do log "$l"; done

# ── promote if the full suite passes ──
if [ "$FAILED" -eq 0 ] && [ "$PASSED" -eq "${#TEST_FILES[@]}" ]; then
    cp "$TOOLS/nizam-new" "$TOOLS/nizam-new-prev.bak" 2>/dev/null
    cp "$BIN" "$TOOLS/nizam-new" && log "PROMOTED nizam-new-fixed7 -> nizam-new (prev saved as nizam-new-prev.bak)"
else
    log "PROMOTION SKIPPED ($PASSED/${#TEST_FILES[@]})"
fi
log "=== RT-UNLINK CHAIN COMPLETE ($PASSED/${#TEST_FILES[@]}) ==="
