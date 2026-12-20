#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <limits.h>

#define K_LIKELY(x) (x)
#define k_idxfail(i, n, f, l) __CPROVER_assert(0, "K slice bound")
#define k_ovf(a, op, b, ty, f, l) __CPROVER_assert(0, "K signed i64 overflow")
#define k_ovf_neg(a, ty, f, l) __CPROVER_assert(0, "K signed i64 neg overflow")
#define K_UNREACHABLE(f, l) __CPROVER_assert(0, "K unreachable")

#include "extracted.h"

int64_t nondet_i64(void);

void harness_event_valid(void) {
    // Full 64-bit signed domain for all 8 Event fields (no bound, no assumptions).
    int64_t seq    = nondet_i64();
    int64_t epoch  = nondet_i64();
    int64_t client = nondet_i64();
    int64_t kind   = nondet_i64();
    int64_t x_mm   = nondet_i64();
    int64_t y_mm   = nondet_i64();
    int64_t z_mm   = nondet_i64();
    int64_t param  = nondet_i64();

    k_net_event_t ev;
    ev.seq_g    = seq;
    ev.epoch_g  = epoch;
    ev.client_g = client;
    ev.kind_g   = kind;
    ev.x_mm_g   = x_mm;
    ev.y_mm_g   = y_mm;
    ev.z_mm_g   = z_mm;
    ev.param_g  = param;

    k_loc loc = { "net_sync.k", 60 };
    uint8_t actual = k_net_valid_event(ev, &loc);

    bool hdr_ok   = (seq > 0) && (epoch > 0) && (client > 0);
    bool kind_ok  = (kind >= 1) && (kind <= 6);
    bool coord_ok = (x_mm >= -1000000 && x_mm <= 1000000)
                 && (y_mm >= -1000000 && y_mm <= 1000000)
                 && (z_mm >= -1000000 && z_mm <= 1000000);
    bool param_ok = (param >= 0) && (param <= 100000);
    bool expected = hdr_ok && kind_ok && coord_ok && param_ok;

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(actual == 1), "cover: valid event accepted");
    __CPROVER_assert(!(actual == 0 && !hdr_ok), "cover: non-positive header rejected");
    __CPROVER_assert(!(actual == 0 && hdr_ok && !kind_ok), "cover: invalid kind rejected");
    __CPROVER_assert(!(actual == 0 && hdr_ok && kind_ok && !coord_ok), "cover: out-of-range coord rejected");
    __CPROVER_assert(!(actual == 0 && hdr_ok && kind_ok && coord_ok && !param_ok), "cover: out-of-range param rejected");
    __CPROVER_assert((bool)actual == expected, "R4: net_sync valid_event full 64-bit domain predicate");
}
