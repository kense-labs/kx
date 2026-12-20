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

unsigned char nondet_uchar(void);
int64_t nondet_i64(void);

static bool oracle_parse_u32_token(const uint8_t *buf, int64_t len, int64_t *pos,
                                   int64_t max_val, int64_t *val_out) {
    if (*pos < 0 || *pos >= len || max_val < 0 || max_val > 100000000) {
        *val_out = -1;
        return false;
    }
    int64_t i = *pos;
    while (i < len && (buf[i] == ' ' || buf[i] == '\t' || buf[i] == '\r' || buf[i] == '\n')) {
        i += 1;
    }
    if (i >= len || buf[i] < '0' || buf[i] > '9') {
        *val_out = -1;
        return false;
    }
    int64_t val = 0;
    int64_t digits = 0;
    while (i < len && buf[i] >= '0' && buf[i] <= '9') {
        int64_t d = (int64_t)(buf[i] - '0');
        if (val > (max_val - d) / 10) {
            *val_out = -1;
            return false;
        }
        val = val * 10 + d;
        digits += 1;
        i += 1;
    }
    if (digits == 0 || val > max_val) {
        *val_out = -1;
        return false;
    }
    *pos = i;
    *val_out = val;
    return true;
}

void harness_gltf_parser(void) {
    // Bound: len in 0..10 (covers empty, whitespace prefix, 9+ digits exceeding MAX_U32_VAL=10^8,
    // and non-digit rejection; longer buffers repeat the exact same whitespace/digit loops).
    int64_t len = (int64_t)(nondet_uchar() % 11);
    uint8_t buf[10];
    for (int64_t i = 0; i < len; ++i) buf[i] = nondet_uchar();

    // Symbolic start_pos covers negative OOB (-1), in-range [0..len-1], and len OOB.
    int64_t start_pos = (int64_t)(nondet_uchar() % (unsigned char)(len + 3)) - 1;
    // Unconstrained full 64-bit max_val (covers <0, 0, small, 10^8 boundary, >10^8).
    int64_t max_val = nondet_i64();

    int64_t pos = start_pos;
    uint8_t ok = 0;
    k_loc loc = { "gltf.k", 49 };
    int64_t actual = k_gltf_parse_u32_token(buf, len, &pos, max_val, &ok, &loc);

    int64_t exp_pos = start_pos;
    int64_t exp_val = -1;
    bool exp_ok = oracle_parse_u32_token(buf, len, &exp_pos, max_val, &exp_val);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && actual > 0 && start_pos >= 0 && start_pos < len && buf[start_pos] == ' '),
                     "cover: valid whitespace-prefixed integer");
    __CPROVER_assert(!(ok && actual == 0), "cover: valid zero token");
    __CPROVER_assert(!(!ok && start_pos >= 0 && start_pos < len && max_val >= 0 && max_val <= 100000000 &&
                       buf[start_pos] >= '0' && buf[start_pos] <= '9'),
                     "cover: rejected integer exceeding max_val");
    __CPROVER_assert(!(!ok && (start_pos < 0 || start_pos >= len || max_val < 0 || max_val > 100000000)),
                     "cover: rejected out-of-range pos or max_val");
    __CPROVER_assert(!(!ok && start_pos >= 0 && start_pos < len && buf[start_pos] == '-'),
                     "cover: rejected negative token");
    __CPROVER_assert(((bool)ok == exp_ok) && actual == exp_val && pos == exp_pos,
                     "R5: gltf parse_u32_token oracle equivalence");
    __CPROVER_assert(!ok || (actual >= 0 && actual <= max_val && pos > start_pos && pos <= len),
                     "R5b: valid token bounds and strict progress");
}
