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

static int64_t oracle_select_lod(int64_t dist_mm, int64_t prev_lod, int64_t hys_mm) {
    int64_t d = (dist_mm < 0) ? 0 : dist_mm;
    int64_t h = (hys_mm < 0) ? 0 : (hys_mm > 5000 ? 5000 : hys_mm);
    int64_t base = (d < 28000) ? 0 : (d < 68000 ? 1 : (d < 140000 ? 2 : 3));
    if (prev_lod < 0 || prev_lod > 3 || h == 0) return base;
    if (prev_lod == 0) return (d < 28000 + h) ? 0 : base;
    if (prev_lod == 1) return (d >= 28000 - h && d < 68000 + h) ? 1 : base;
    if (prev_lod == 2) return (d >= 68000 - h && d < 140000 + h) ? 2 : base;
    return (d >= 140000 - h) ? 3 : base;
}

void harness_lod_select(void) {
    // Unconstrained full 64-bit signed inputs (no bounds, no assumptions).
    int64_t dist_mm = nondet_i64();
    int64_t prev_lod = nondet_i64();
    int64_t hys_mm = nondet_i64();
    int64_t dist_mm2 = nondet_i64();

    k_loc loc = { "culling.k", 84 };
    int64_t actual = k_culling_select_lod(dist_mm, prev_lod, hys_mm, &loc);
    int64_t expected = oracle_select_lod(dist_mm, prev_lod, hys_mm);
    int64_t actual2 = k_culling_select_lod(dist_mm2, prev_lod, hys_mm, &loc);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(actual == 0 && prev_lod == 0 && dist_mm >= 28000), "cover: hysteresis holds LOD0");
    __CPROVER_assert(!(actual == 1 && prev_lod == 1 && dist_mm < 28000), "cover: hysteresis holds LOD1");
    __CPROVER_assert(!(actual == 2), "cover: LOD2 selected");
    __CPROVER_assert(!(actual == 3), "cover: LOD3 selected");
    __CPROVER_assert(!(prev_lod < 0 || prev_lod > 3), "cover: invalid prev_lod fallback");

    __CPROVER_assert(actual >= 0 && actual <= 3, "R8a: LOD output strictly in [0, 3]");
    __CPROVER_assert(!(dist_mm <= dist_mm2) || (actual <= actual2), "R8b: monotonic in distance");
    __CPROVER_assert(actual == expected, "R8: culling select_lod full 64-bit oracle equivalence");
}
