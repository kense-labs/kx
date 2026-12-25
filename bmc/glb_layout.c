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
#define K_RANGE(v, lo, hi, t, f, l) ((__CPROVER_assert((int64_t)(v) >= (lo) && (int64_t)(v) <= (hi), "K range cast")), (v))

#include "extracted.h"

int64_t nondet_i64(void);

static bool oracle_validate_glb_layout(int64_t json_len, int64_t bin_len, k_glb_layout_t *out) {
    *out = (k_glb_layout_t){0};
    if (json_len <= 0 || json_len > 16777216) return false;
    if (bin_len < 0 || bin_len > 16777216) return false;
    int64_t jpad = (json_len + 3) & ~3LL;
    int64_t bpad = (bin_len == 0) ? 0 : ((bin_len + 3) & ~3LL);
    bool has_bin = (bpad > 0);
    int64_t total = 20 + jpad + (has_bin ? (8 + bpad) : 0);
    if (total > 16777216) return false;
    out->json_len_g = (uint32_t)jpad;
    out->bin_len_g = (uint32_t)bpad;
    out->total_len_g = (uint32_t)total;
    out->has_bin_g = has_bin ? 1 : 0;
    return true;
}

void harness_glb_layout(void) {
    // Unconstrained full 64-bit signed (json_len, bin_len): no bounds, no assumptions.
    int64_t json_len = nondet_i64();
    int64_t bin_len = nondet_i64();

    uint8_t ok = 0;
    k_loc loc = { "solid_model.k", 104 };
    k_glb_layout_t actual = k_solid_validate_glb_layout(json_len, bin_len, &ok, &loc);

    k_glb_layout_t exp = {0};
    bool exp_ok = oracle_validate_glb_layout(json_len, bin_len, &exp);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && !actual.has_bin_g && (json_len & 3) != 0), "cover: JSON-only unaligned padded GLB accepted");
    __CPROVER_assert(!(ok && actual.has_bin_g && (bin_len & 3) != 0), "cover: JSON+BIN unaligned padded GLB accepted");
    __CPROVER_assert(!(!ok && json_len <= 0), "cover: empty/negative JSON rejected");
    __CPROVER_assert(!(!ok && json_len > 0 && bin_len < 0), "cover: negative BIN rejected");
    __CPROVER_assert(!(!ok && json_len > 0 && json_len <= 16777216 && bin_len >= 0 && bin_len <= 16777216), "cover: combined >16MiB GLB overflow rejected");

    if (ok) {
        __CPROVER_assert((actual.json_len_g & 3u) == 0u && (actual.bin_len_g & 3u) == 0u && (actual.total_len_g & 3u) == 0u,
                         "R15a: GLB chunk and total lengths strictly 4-byte aligned");
        __CPROVER_assert(actual.total_len_g >= 24u && actual.total_len_g <= 16777216u,
                         "R15b: GLB total length within [24, 16MiB]");
    }
    bool eq = ((bool)ok == exp_ok) &&
              actual.json_len_g == exp.json_len_g &&
              actual.bin_len_g == exp.bin_len_g &&
              actual.total_len_g == exp.total_len_g &&
              actual.has_bin_g == exp.has_bin_g;
    __CPROVER_assert(eq, "R15: solid_model validate_glb_layout full 64-bit alignment and oracle equivalence");
}
