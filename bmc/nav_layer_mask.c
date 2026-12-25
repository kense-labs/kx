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

uint32_t nondet_u32(void);
unsigned char nondet_uchar(void);

static bool eq_lit(const uint8_t *buf, int64_t len, const char *lit, int64_t lit_len) {
    if (len != lit_len) return false;
    for (int64_t i = 0; i < lit_len; ++i) {
        if (buf[i] != (uint8_t)lit[i]) return false;
    }
    return true;
}

static int64_t oracle_parse_process_mode(const uint8_t *buf, int64_t len) {
    if (eq_lit(buf, len, "inherit", 7)) return 0;
    if (eq_lit(buf, len, "pausable", 8)) return 1;
    if (eq_lit(buf, len, "when_paused", 11)) return 2;
    if (eq_lit(buf, len, "always", 6)) return 3;
    if (eq_lit(buf, len, "disabled", 8)) return 4;
    return -1;
}

void harness_nav_layer_mask(void) {
    // Part A: unconstrained full 32-bit navigation layer bitmasks.
    uint32_t cell_mask = nondet_u32();
    uint32_t agent_mask = nondet_u32();
    k_loc loc_nav = { "nav3d.k", 96 };
    uint8_t mask_act = k_nav3d_layer_mask_allows(cell_mask, agent_mask, &loc_nav);
    uint8_t mask_sym = k_nav3d_layer_mask_allows(agent_mask, cell_mask, &loc_nav);
    uint8_t mask_zero = k_nav3d_layer_mask_allows(cell_mask, 0u, &loc_nav);
    bool mask_exp = ((cell_mask & agent_mask) != 0u);

    // Part B: arbitrary byte slice of length 0..13 (covers empty, lengths 6/7/8/11, and >11).
    int64_t len = (int64_t)(nondet_uchar() % 14);
    uint8_t buf[13];
    for (int64_t i = 0; i < len; ++i) buf[i] = nondet_uchar();
    k_loc loc_ir = { "world_ir.k", 234 };
    int64_t mode_act = k_world_ir_parse_process_mode(buf, len, &loc_ir);
    int64_t mode_exp = oracle_parse_process_mode(buf, len);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!mask_act, "cover: nav layer bitmask overlap allowed");
    __CPROVER_assert(!(mask_act == 0), "cover: nav layer bitmask disjoint denied");
    __CPROVER_assert(!(mode_act == 0 || mode_act == 1), "cover: process mode inherit or pausable");
    __CPROVER_assert(!(mode_act >= 2 && mode_act <= 4), "cover: process mode when_paused always or disabled");
    __CPROVER_assert(!(mode_act == -1 && len > 0), "cover: unknown process mode rejected");

    __CPROVER_assert((bool)mask_act == mask_exp && mask_act == mask_sym && mask_zero == 0,
                     "R13a: nav3d layer_mask_allows 32-bit bitmask algebra");
    __CPROVER_assert(mode_act >= -1 && mode_act <= 4,
                     "R13b: parse_process_mode_code output strictly in [-1, 4]");
    __CPROVER_assert(mode_act == mode_exp && (bool)mask_act == mask_exp,
                     "R13: nav3d layer_mask_allows and world_ir parse_process_mode_code oracle equivalence");
}
