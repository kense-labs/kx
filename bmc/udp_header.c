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

static uint32_t ref_u32_le(const uint8_t *b, int64_t o) {
    return (uint32_t)b[o] | ((uint32_t)b[o + 1] << 8) | ((uint32_t)b[o + 2] << 16) | ((uint32_t)b[o + 3] << 24);
}

static bool oracle_decode_header(const uint8_t *buf, int64_t len, k_udp_header_t *out) {
    *out = (k_udp_header_t){0};
    if (len < 24 || len > 1200) return false;
    uint32_t magic = ref_u32_le(buf, 0);
    if (magic != 1264077875u) return false;
    uint32_t vk = ref_u32_le(buf, 4);
    uint32_t ver = (vk >> 16) & 65535u;
    uint32_t kind = vk & 65535u;
    if (ver != 1u || kind < 1u || kind > 4u) return false;
    uint32_t epoch = ref_u32_le(buf, 8);
    uint32_t seq = ref_u32_le(buf, 12);
    uint32_t ack = ref_u32_le(buf, 16);
    uint32_t ap = ref_u32_le(buf, 20);
    uint32_t ack_bits = (ap >> 12) & 1048575u;
    uint32_t payload = ap & 4095u;
    if (epoch == 0u || seq == 0u) return false;
    if ((int64_t)payload + 24 != len) return false;
    out->magic_g = magic;
    out->version_g = ver;
    out->kind_g = kind;
    out->epoch_g = epoch;
    out->seq_g = seq;
    out->ack_g = ack;
    out->ack_bits_g = ack_bits;
    out->payload_g = payload;
    return true;
}

void harness_udp_header(void) {
    // Bound: len in 0..44 (covers short <24, exact 24 ACK_ONLY, 40 INPUT, arbitrary payload)
    // plus oversized 1201 (> MAX_PACKET=1200). decode_header only indexes bytes 0..23 after
    // verifying 24 <= len <= 1200, so larger valid payloads execute identical header logic.
    unsigned char raw = nondet_uchar();
    int64_t len = (raw == 255) ? 1201 : (int64_t)(raw % 45);
    uint8_t buf[44];
    int64_t fill = (len > 44) ? 44 : len;
    for (int64_t i = 0; i < fill; ++i) buf[i] = nondet_uchar();

    uint8_t ok = 0;
    k_loc loc = { "net_udp.k", 100 };
    k_udp_header_t actual = k_udp_decode_header(buf, len, &ok, &loc);

    k_udp_header_t exp = {0};
    bool exp_ok = oracle_decode_header(buf, len, &exp);

    __CPROVER_assert(0, "cover: body");
    __CPROVER_assert(!(ok && actual.kind_g == 1 && actual.payload_g == 16), "cover: valid INPUT header");
    __CPROVER_assert(!(ok && actual.kind_g == 4 && actual.payload_g == 0), "cover: valid ACK_ONLY header");
    __CPROVER_assert(!(!ok && len < 24), "cover: rejected short packet");
    __CPROVER_assert(!(!ok && len > 1200), "cover: rejected oversized packet");
    __CPROVER_assert(!(!ok && len >= 24 && len <= 1200), "cover: rejected malformed header fields");

    bool eq = ((bool)ok == exp_ok) &&
              actual.magic_g == exp.magic_g &&
              actual.version_g == exp.version_g &&
              actual.kind_g == exp.kind_g &&
              actual.epoch_g == exp.epoch_g &&
              actual.seq_g == exp.seq_g &&
              actual.ack_g == exp.ack_g &&
              actual.ack_bits_g == exp.ack_bits_g &&
              actual.payload_g == exp.payload_g;
    __CPROVER_assert(eq, "R6: net_udp decode_header binary wire oracle equivalence");
}
