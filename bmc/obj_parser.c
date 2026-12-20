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

static int64_t oracle_parse_face_index(const uint8_t *buf, int64_t len, int64_t vcount) {
    if (len == 0 || vcount <= 0 || vcount > 1000000) return -1;
    int64_t i = 0;
    bool neg = false;
    if (buf[0] == '-') {
        neg = true;
        i = 1;
    }
    int64_t digits = 0;
    int64_t val = 0;
    for (; i < len; ++i) {
        uint8_t c = buf[i];
        if (c == '/') break;
        if (c < '0' || c > '9') return -1;
        if (val > 1000000) return -1;
        val = val * 10 + (int64_t)(c - '0');
        digits += 1;
    }
    if (digits == 0 || val == 0) return -1;
    int64_t idx = neg ? (vcount - val) : (val - 1);
    if (idx < 0 || idx >= vcount) return -1;
    return idx;
}

void harness_obj_parser(void) {
    // Bound: len in 0..10 (covers empty, sign, slash suffix, 8+ digits > MAX_INDEX_VAL).
    int64_t len = (int64_t)(nondet_uchar() % 11);
    uint8_t buf[10];
    for (int64_t i = 0; i < len; ++i) buf[i] = nondet_uchar();

    // Symbolic vertex_count covering negative, zero, positive, and > MAX_INDEX_VAL.
    unsigned char vc_sel = nondet_uchar();
    int64_t vcount = (vc_sel == 255) ? 1000001 : ((int64_t)(vc_sel % 21) - 4);

    k_loc loc = { "mesh_obj.k", 16 };
    int64_t actual = k_obj_parse_face_index(buf, len, vcount, &loc);
    int64_t expected = oracle_parse_face_index(buf, len, vcount);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(len == 0), "cover: empty token");
    __CPROVER_assert(!(expected >= 0 && len >= 1 && buf[0] != '-'), "cover: valid positive index");
    __CPROVER_assert(!(expected >= 0 && len >= 2 && buf[0] == '-'), "cover: valid negative index");
    __CPROVER_assert(!(expected >= 0 && len >= 3 && buf[1] == '/'), "cover: slash suffix");
    __CPROVER_assert(!(expected == -1 && len > 0 && vcount > 0), "cover: rejected malformed or OOB");
    __CPROVER_assert(actual == expected, "R2: obj parse_face_index oracle equivalence");
}
