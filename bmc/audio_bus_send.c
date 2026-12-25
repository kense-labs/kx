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
unsigned char nondet_uchar(void);

static bool oracle_can_route_bus(const int64_t *table, int64_t len,
                                 int64_t count, int64_t idx, int64_t target) {
    if (count <= 0 || count > 16 || count > len) return false;
    if (idx <= 0 || idx >= count || target < 0 || target >= count || target == idx) return false;
    int64_t walk = target;
    for (int step = 0; step < 16; ++step) {
        if (walk == idx) return false;
        if (walk <= 0) return true;
        if (walk >= count) return false;
        walk = table[walk];
    }
    return false;
}

void harness_audio_bus_send(void) {
    // Bound: slice length in 0..16 (MAX_BUSES = 16); entries & args unconstrained full 64-bit signed.
    int64_t len = (int64_t)(nondet_uchar() % 17);
    int64_t table[16];
    for (int64_t i = 0; i < len; ++i) {
        table[i] = nondet_i64();
    }
    int64_t count = nondet_i64();
    int64_t idx = nondet_i64();
    int64_t target = nondet_i64();

    k_loc loc = { "audio_bus.k", 136 };
    uint8_t actual = k_audio_can_route_bus(table, len, count, idx, target, &loc);
    bool expected = oracle_can_route_bus(table, len, count, idx, target);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(actual && target == 0), "cover: direct route to Master accepted");
    __CPROVER_assert(!(actual && target > 0), "cover: multi-hop DAG route accepted");
    __CPROVER_assert(!(!actual && count > 1 && count <= len && count <= 16 && idx == 0), "cover: Master reroute rejected");
    __CPROVER_assert(!(!actual && count > 1 && count <= len && count <= 16 && idx > 0 && idx < count && target == idx), "cover: self-loop rejected");
    __CPROVER_assert(!(!actual && count >= 3 && count <= len && count <= 16 && idx > 0 && idx < count && target > 0 && target < count && target != idx && table[target] == idx), "cover: 2-cycle rejected");

    __CPROVER_assert(!actual || (count > 0 && count <= 16 && count <= len && idx > 0 && idx < count && target >= 0 && target < count && target != idx),
                     "R11a: accepted send preserves Master root sink and bus bounds");
    __CPROVER_assert((bool)actual == expected,
                     "R11: audio_bus can_route_bus cycle-free DAG oracle equivalence");
}
