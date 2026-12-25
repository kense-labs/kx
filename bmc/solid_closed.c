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
uint64_t nondet_u64(void);
unsigned char nondet_uchar(void);

static bool oracle_check_closed(const uint64_t *edges, int64_t n, int64_t vertex_count) {
    if (vertex_count <= 0 || vertex_count > 1000000) return false;
    if (n <= 0 || (n & 1) != 0) return false;
    uint64_t vlim = (uint64_t)vertex_count;
    for (int64_t i = 0; i < n; ++i) {
        uint64_t u = edges[i] >> 32;
        uint64_t v = edges[i] & 0xFFFFFFFFULL;
        if (u >= vlim || v >= vlim || u == v) return false;
        if (i > 0 && edges[i - 1] >= edges[i]) return false;
    }
    for (int64_t i = 0; i < n; ++i) {
        uint64_t u = edges[i] >> 32;
        uint64_t v = edges[i] & 0xFFFFFFFFULL;
        uint64_t rev = (v << 32) | u;
        bool has_rev = false;
        for (int64_t k = 0; k < n; ++k) {
            if (edges[k] == rev) { has_rev = true; break; }
        }
        if (!has_rev) return false;
    }
    return true;
}

void harness_solid_closed(void) {
    // Bound: len in 0..6 (covers empty 0, odd 1..5, paired 2, open 4, closed 2-face shell 6,
    // duplicate non-manifold edge, degenerate self-loop, and out-of-range vertex);
    // vertex_count & edge keys are unconstrained full 64-bit values.
    int64_t len = (int64_t)(nondet_uchar() % 7);
    uint64_t edges[6];
    for (int64_t i = 0; i < len; ++i) {
        edges[i] = nondet_u64();
    }
    int64_t vertex_count = nondet_i64();

    k_loc loc = { "solid_model.k", 63 };
    uint8_t actual = k_solid_check_closed(edges, len, vertex_count, &loc);
    bool expected = oracle_check_closed(edges, len, vertex_count);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(actual && len == 2), "cover: minimal closed edge pair accepted");
    __CPROVER_assert(!(actual && len == 6), "cover: closed 2-face shell (6 half-edges) accepted");
    __CPROVER_assert(!(!actual && len == 2 && vertex_count == 4 && edges[0] == edges[1]), "cover: duplicate non-manifold edge rejected");
    __CPROVER_assert(!(!actual && len == 2 && vertex_count == 4 && (edges[0] >> 32) == (edges[0] & 0xFFFFFFFFULL)), "cover: degenerate self-loop rejected");
    __CPROVER_assert(!(!actual && len == 2 && vertex_count == 4 && edges[0] < edges[1] && (edges[0] >> 32) < 4 && (edges[0] & 0xFFFFFFFFULL) < 4 && (edges[0] >> 32) != (edges[0] & 0xFFFFFFFFULL)), "cover: unmatched open boundary edge rejected");

    __CPROVER_assert(!actual || (vertex_count > 0 && vertex_count <= 1000000 && len > 0 && (len & 1) == 0),
                     "R14a: closed manifold implies positive even half-edges and bounded vertex_count");
    __CPROVER_assert((bool)actual == expected,
                     "R14: solid_model check_closed_manifold_edges oracle equivalence");
}
