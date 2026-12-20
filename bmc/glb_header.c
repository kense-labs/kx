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

unsigned char nondet_uchar(void);

static uint32_t ref_u32_le(const uint8_t *b, int64_t o) {
    return (uint32_t)b[o] | ((uint32_t)b[o + 1] << 8) | ((uint32_t)b[o + 2] << 16) | ((uint32_t)b[o + 3] << 24);
}

static bool oracle_parse_glb_header(const uint8_t *buf, int64_t len, k_glb_header_t *out) {
    *out = (k_glb_header_t){0};
    if (len < 20 || len > 16777216) return false;
    uint32_t magic = ref_u32_le(buf, 0);
    uint32_t ver = ref_u32_le(buf, 4);
    uint32_t total = ref_u32_le(buf, 8);
    if (magic != 1179937895u || ver != 2u) return false;
    if ((int64_t)total != len || (total & 3u) != 0u) return false;
    uint32_t jlen = ref_u32_le(buf, 12);
    uint32_t jtype = ref_u32_le(buf, 16);
    if (jtype != 1313821514u || jlen == 0u || (jlen & 3u) != 0u) return false;
    int64_t json_end = 20 + (int64_t)jlen;
    if (json_end > len) return false;
    uint32_t bin_off = 0, bin_len = 0;
    if (json_end < len) {
        if (json_end + 8 > len) return false;
        uint32_t blen = ref_u32_le(buf, json_end);
        uint32_t btype = ref_u32_le(buf, json_end + 4);
        if (btype != 5130562u || (blen & 3u) != 0u) return false;
        if (json_end + 8 + (int64_t)blen != len) return false;
        bin_off = (uint32_t)(json_end + 8);
        bin_len = blen;
    }
    out->magic_g = magic;
    out->version_g = ver;
    out->length_g = total;
    out->json_len_g = jlen;
    out->bin_off_g = bin_off;
    out->bin_len_g = bin_len;
    return true;
}

void harness_glb_header(void) {
    // Bound: len in 0..48 (covers <20 short, exact 24 JSON-only, 32..48 JSON+BIN chunks,
    // misaligned lengths, and malicious u32 wraparound jlen=0xFFFFFFFC) plus oversized 16777217 (>16MiB).
    unsigned char raw = nondet_uchar();
    int64_t len = (raw == 255) ? 16777217 : (int64_t)(raw % 49);
    uint8_t buf[48];
    int64_t fill = (len > 48) ? 48 : len;
    for (int64_t i = 0; i < fill; ++i) buf[i] = nondet_uchar();

    uint8_t ok = 0;
    k_loc loc = { "gltf.k", 367 };
    k_glb_header_t actual = k_gltf_parse_glb_header(buf, len, &ok, &loc);

    k_glb_header_t exp = {0};
    bool exp_ok = oracle_parse_glb_header(buf, len, &exp);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && actual.bin_len_g == 0), "cover: valid JSON-only GLB");
    __CPROVER_assert(!(ok && actual.bin_len_g > 0), "cover: valid JSON+BIN GLB");
    __CPROVER_assert(!(!ok && len < 20), "cover: rejected short GLB");
    __CPROVER_assert(!(!ok && len > 16777216), "cover: rejected oversized GLB");
    __CPROVER_assert(!(!ok && len >= 20 && len <= 48), "cover: rejected malformed or wraparound GLB");

    bool eq = ((bool)ok == exp_ok) &&
              actual.magic_g == exp.magic_g &&
              actual.version_g == exp.version_g &&
              actual.length_g == exp.length_g &&
              actual.json_len_g == exp.json_len_g &&
              actual.bin_off_g == exp.bin_off_g &&
              actual.bin_len_g == exp.bin_len_g;
    __CPROVER_assert(eq, "R7: gltf parse_glb_header container safety and oracle equivalence");
}
