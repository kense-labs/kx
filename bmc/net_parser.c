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

unsigned char nondet_uchar(void);

static bool oracle_parse_i64_field(const uint8_t *buf, int64_t len, int64_t *pos,
                                   uint8_t sep, uint8_t last, int64_t *val_out) {
    if (*pos >= len) { *val_out = 0; return false; }
    bool neg = false;
    if (buf[*pos] == '-') {
        neg = true;
        *pos += 1;
    }
    int64_t digits = 0;
    int64_t val = 0;
    while (*pos < len) {
        uint8_t c = buf[*pos];
        if (c == sep || c == '\n' || c == '\r') break;
        if (c < '0' || c > '9') { *val_out = 0; return false; }
        if (val > 100000000) { *val_out = 0; return false; }
        val = val * 10 + (int64_t)(c - '0');
        digits += 1;
        *pos += 1;
    }
    if (digits == 0) { *val_out = 0; return false; }
    if (!last) {
        if (*pos >= len || buf[*pos] != sep) { *val_out = 0; return false; }
        *pos += 1;
    } else {
        if (*pos < len && buf[*pos] != '\n' && buf[*pos] != '\r') { *val_out = 0; return false; }
    }
    *val_out = neg ? -val : val;
    return true;
}

void harness_net_parser(void) {
    // Bound: len in 0..10 (covers empty, sign, separator, CR/LF, and 10 digits > 100000000 guard).
    int64_t len = (int64_t)(nondet_uchar() % 11);
    uint8_t buf[10];
    for (int64_t i = 0; i < len; ++i) buf[i] = nondet_uchar();

    int64_t start_pos = (len == 0) ? 0 : (int64_t)(nondet_uchar() % (unsigned char)(len + 1));
    uint8_t last = nondet_uchar() & 1;
    uint8_t sep = ',';

    int64_t pos = start_pos;
    uint8_t ok = 0;
    k_loc loc = { "net_sync.k", 99 };
    int64_t actual = k_net_parse_i64_field(buf, len, &pos, sep, last, &ok, &loc);

    int64_t exp_pos = start_pos;
    int64_t exp_val = 0;
    bool exp_ok = oracle_parse_i64_field(buf, len, &exp_pos, sep, last, &exp_val);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && !last && actual > 0), "cover: positive delimited field");
    __CPROVER_assert(!(ok && last && actual < 0), "cover: negative final field");
    __CPROVER_assert(!(!ok && len > 0), "cover: rejected malformed field");
    __CPROVER_assert(!(pos >= start_pos && pos <= len), "cover: monotonic pos");
    __CPROVER_assert(pos >= start_pos && pos <= len, "R3a: pos stays within [start_pos, len]");
    __CPROVER_assert(((bool)ok == exp_ok) && (!exp_ok || (actual == exp_val && pos == exp_pos)),
                     "R3: net_sync parse_i64_field oracle equivalence");
}
