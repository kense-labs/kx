#include <stdint.h>
#include <stdbool.h>
#include <limits.h>

#define K_LIKELY(x) (x)
#define k_idxfail(i, n, f, l) __CPROVER_assert(0, "K slice bound")
#define k_ovf(a, op, b, ty, f, l) __CPROVER_assert(0, "K signed i64 overflow")
#define k_ovf_neg(a, ty, f, l) __CPROVER_assert(0, "K signed i64 neg overflow")
#define K_UNREACHABLE(f, l) __CPROVER_assert(0, "K unreachable")

#include "extracted.h"

int64_t nondet_i64(void);

void harness_terrain_index(void) {
    // Bound: none, full 64-bit signed range for both gx and gz.
    int64_t gx = nondet_i64();
    int64_t gz = nondet_i64();
    k_loc loc = { "terrain.k", 22 };
    int64_t actual = k_terrain_cell_index(gx, gz, &loc);

    bool in_bounds = (gx >= 0 && gx < 48 && gz >= 0 && gz < 48);
    bool ok = in_bounds
        ? (actual >= 0 && actual < 2304 && (actual / 48) == gz && (actual % 48) == gx)
        : (actual == -1);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!in_bounds, "cover: in bounds");
    __CPROVER_assert(!(gx < 0), "cover: negative gx");
    __CPROVER_assert(!(gz >= 48), "cover: overflow gz");
    __CPROVER_assert(!(gx == 47 && gz == 47), "cover: max corner");
    __CPROVER_assert(ok, "R1: terrain cell_index bounds and bijection");
}
