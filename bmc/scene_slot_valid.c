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
uint32_t nondet_u32(void);
unsigned char nondet_uchar(void);

static bool oracle_validate_slot_gen(int64_t slot, uint32_t gen, int64_t pool_len,
                                     uint8_t alive, uint32_t slot_gen) {
    if (slot < 0 || pool_len <= 0 || slot >= pool_len) return false;
    if (alive == 0 || gen == 0) return false;
    return slot_gen == gen;
}

void harness_scene_slot_valid(void) {
    // Unconstrained full-width symbolic inputs (no bounds, no assumptions).
    int64_t slot = nondet_i64();
    uint32_t gen = nondet_u32();
    int64_t pool_len = nondet_i64();
    uint8_t alive = nondet_uchar() & 1u;
    uint32_t slot_gen = nondet_u32();

    k_loc loc = { "scene_tree.k", 176 };
    uint8_t actual = k_scene_validate_slot_gen(slot, gen, pool_len, alive, slot_gen, &loc);
    bool expected = oracle_validate_slot_gen(slot, gen, pool_len, alive, slot_gen);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!expected, "cover: valid handle accepted");
    __CPROVER_assert(!(slot < 0 || pool_len <= 0 || slot >= pool_len), "cover: OOB or empty pool rejected");
    __CPROVER_assert(!(slot >= 0 && pool_len > 0 && slot < pool_len && alive == 0), "cover: dead slot rejected");
    __CPROVER_assert(!(slot >= 0 && pool_len > 0 && slot < pool_len && alive != 0 && gen != 0 && slot_gen != gen), "cover: stale ABA gen rejected");
    __CPROVER_assert(!(slot >= 0 && pool_len > 0 && slot < pool_len && alive != 0 && gen == 0), "cover: zero gen sentinel rejected");

    __CPROVER_assert(!actual || (slot >= 0 && slot < pool_len && alive != 0 && gen != 0 && slot_gen == gen),
                     "R9a: accepted slot strictly in-bounds and matching live generation");
    __CPROVER_assert((bool)actual == expected,
                     "R9: scene_tree validate_slot_gen full-width ABA oracle equivalence");
}
