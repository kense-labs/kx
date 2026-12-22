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

static int64_t oracle_layer_cell_index(int64_t layer, int64_t cx, int64_t cz,
                                       int64_t grid_w, int64_t grid_h, int64_t num_layers) {
    if (grid_w <= 0 || grid_w > 128 || grid_h <= 0 || grid_h > 128) return -1;
    if (num_layers <= 0 || num_layers > 2) return -1;
    if (layer < 0 || layer >= num_layers || cx < 0 || cx >= grid_w || cz < 0 || cz >= grid_h) return -1;
    uint32_t gw = (uint32_t)(uint8_t)grid_w;
    uint32_t gh = (uint32_t)(uint8_t)grid_h;
    uint32_t stride = gw * gh;
    uint32_t idx = (layer ? stride : 0u) + (uint32_t)(uint8_t)cz * gw + (uint32_t)(uint8_t)cx;
    if (idx >= 32768u) return -1;
    return (int64_t)idx;
}

void harness_nav_cell_index(void) {
    // Unconstrained full 64-bit signed inputs (no bounds, no assumptions).
    int64_t layer = nondet_i64();
    int64_t cx = nondet_i64();
    int64_t cz = nondet_i64();
    int64_t grid_w = nondet_i64();
    int64_t grid_h = nondet_i64();
    int64_t num_layers = nondet_i64();

    k_loc loc = { "nav3d.k", 85 };
    int64_t actual = k_nav3d_layer_cell_index(layer, cx, cz, grid_w, grid_h, num_layers, &loc);
    int64_t expected = oracle_layer_cell_index(layer, cx, cz, grid_w, grid_h, num_layers);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(actual >= 0 && layer == 0), "cover: valid ground layer 0 cell");
    __CPROVER_assert(!(actual >= 0 && layer == 1), "cover: valid upper deck layer 1 cell");
    __CPROVER_assert(!(actual == 32767), "cover: max flat cell 32767 reached");
    __CPROVER_assert(!(actual == -1 && (grid_w <= 0 || grid_w > 128 || grid_h <= 0 || grid_h > 128 || num_layers <= 0 || num_layers > 2)), "cover: invalid grid dims rejected");
    __CPROVER_assert(!(actual == -1 && grid_w > 0 && grid_w <= 128 && grid_h > 0 && grid_h <= 128 && num_layers > 0 && num_layers <= 2), "cover: out-of-range coords rejected");

    bool ok_bijection = true;
    if (actual >= 0) {
        uint32_t gw = (uint32_t)(uint8_t)grid_w;
        uint32_t gh = (uint32_t)(uint8_t)grid_h;
        uint32_t stride = gw * gh;
        uint32_t layer_base = layer ? stride : 0u;
        uint32_t row_base = layer_base + (uint32_t)(uint8_t)cz * gw;
        uint32_t u = (uint32_t)actual;
        // Euclidean quotient/remainder uniqueness proves exact inverse bijection for (layer, cz, cx).
        ok_bijection = (actual < 32768)
            && (u < (uint32_t)(uint8_t)num_layers * stride)
            && (layer_base <= u && u < layer_base + stride)
            && (row_base <= u && u < row_base + gw)
            && (u - row_base == (uint32_t)(uint8_t)cx);
    }
    __CPROVER_assert(ok_bijection, "R10a: valid index strictly in [0, 32768) with exact inverse bijection");
    __CPROVER_assert(actual == expected, "R10: nav3d layer_cell_index full 64-bit bounds and bijection");
}
