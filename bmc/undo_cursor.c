#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <limits.h>

#define K_LIKELY(x) (x)
#define k_idxfail(i, n, f, l) __CPROVER_assert(0, "K slice bound")
#define k_ovf(a, op, b, ty, f, l) __CPROVER_assert(0, "K signed i64 overflow")
#define k_ovf_neg(a, ty, f, l) __CPROVER_assert(0, "K signed i64 neg overflow")
#define k_divfail(f, l) __CPROVER_assert(0, "K div zero")
#define k_divovf(f, l) __CPROVER_assert(0, "K div overflow")
#define K_UNREACHABLE(f, l) __CPROVER_assert(0, "K unreachable")

#include "extracted.h"

int64_t nondet_i64(void);

static void oracle_step_cursor(int64_t cursor, int64_t count, int64_t cap, int64_t op,
                               int64_t *out_c, int64_t *out_t, bool *out_ok) {
    if (cap <= 0 || cap > 64 || cursor < 0 || count < 0 || cursor > count || count > cap) {
        *out_c = 0; *out_t = 0; *out_ok = false; return;
    }
    if (op == 3) {
        *out_c = 0; *out_t = 0; *out_ok = true; return;
    }
    if (op == 1) {
        if (cursor <= 0) { *out_c = cursor; *out_t = count; *out_ok = false; return; }
        *out_c = cursor - 1; *out_t = count; *out_ok = true; return;
    }
    if (op == 2) {
        if (cursor >= count) { *out_c = cursor; *out_t = count; *out_ok = false; return; }
        *out_c = cursor + 1; *out_t = count; *out_ok = true; return;
    }
    if (op == 0) {
        if (cursor < cap) { *out_c = cursor + 1; *out_t = cursor + 1; *out_ok = true; return; }
        *out_c = cap; *out_t = cap; *out_ok = true; return;
    }
    *out_c = cursor; *out_t = count; *out_ok = false;
}

void harness_undo_cursor(void) {
    // Unconstrained full 64-bit signed inputs (no bounds, no assumptions).
    int64_t cursor = nondet_i64();
    int64_t count = nondet_i64();
    int64_t cap = nondet_i64();
    int64_t op = nondet_i64();

    k_loc loc = { "undo_redo.k", 52 };
    int64_t nt = 0;
    uint8_t ok = 0;
    int64_t nc = k_undo_step_cursor(cursor, count, cap, op, &nt, &ok, &loc);

    int64_t exp_c = 0, exp_t = 0;
    bool exp_ok = false;
    oracle_step_cursor(cursor, count, cap, op, &exp_c, &exp_t, &exp_ok);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && op == 0 && cursor < count), "cover: commit truncates redo branch");
    __CPROVER_assert(!(ok && op == 0 && cursor == cap), "cover: commit at full cap evicts oldest");
    __CPROVER_assert(!(ok && op == 1), "cover: undo decrements cursor");
    __CPROVER_assert(!(ok && op == 2), "cover: redo increments cursor");
    __CPROVER_assert(!(!ok), "cover: invalid input or noop rejected");

    __CPROVER_assert(!ok || (nc >= 0 && nc <= nt && nt <= cap && cap >= 1 && cap <= 64),
                     "R12a: valid transition keeps 0 <= cursor <= count <= cap");
    __CPROVER_assert(!(ok && op == 0) || (nc == nt),
                     "R12b: commit always truncates forward redo branch");
    __CPROVER_assert(nc == exp_c && nt == exp_t && (bool)ok == exp_ok,
                     "R12: undo_redo step_cursor full 64-bit state-machine oracle equivalence");
}
