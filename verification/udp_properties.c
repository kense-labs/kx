/* Additional worktree properties. These do not alter the archived R6 header harness. */
#include <stdint.h>
#include <stdbool.h>
#include <limits.h>
#define K_LIKELY(x) (x)
#define K_UNLIKELY(x) (x)
#define k_idxfail(i, n, f, l) __CPROVER_assert(0, "K slice bound")
#define k_ovf(a, op, b, ty, f, l) __CPROVER_assert(0, "K signed i64 overflow")
#define k_ovf_neg(a, ty, f, l) __CPROVER_assert(0, "K signed i64 neg overflow")
#define k_divfail(f, l) __CPROVER_assert(0, "K div zero")
#define k_divovf(f, l) __CPROVER_assert(0, "K div overflow")
#define K_UNREACHABLE(f, l) __CPROVER_assert(0, "K unreachable")
#define K_RANGE(v, lo, hi, t, f, l) (__CPROVER_assert((v) >= (lo) && (v) <= (hi), "K range cast"), (v))
#define K_RANGE_U(v, hi, t, f, l) (__CPROVER_assert((v) <= (hi), "K unsigned range cast"), (v))
#define k_stack_check_large(t, n) __CPROVER_assert(0, "K unexpected large write")
#include "extracted.h"

int32_t nondet_i32(void);
uint32_t nondet_u32(void);
uint64_t nondet_u64(void);

static int64_t limit(int64_t x, int64_t bound) {
    return x > bound ? bound : x < -bound ? -bound : x;
}

static uint32_t little(const uint8_t *b) {
    return (uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24;
}

static Cmd command(void) {
    Cmd c;
    c.seq_g = nondet_u32();
    c.tick_g = nondet_u32();
    c.move_x_g = nondet_i32();
    c.move_z_g = nondet_i32();
    c.buttons_g = nondet_u32();
    return c;
}

/* The receiving code sign-extends the four signed 32-bit snapshot fields. */
static State initial(void) {
    State s;
    s.epoch_g = nondet_u32();
    s.tick_g = nondet_u32();
    s.ack_seq_g = nondet_u32();
    s.pos_x_mm_g = nondet_i32();
    s.pos_z_mm_g = nondet_i32();
    s.vel_x_mm_g = nondet_i32();
    s.vel_z_mm_g = nondet_i32();
    s.digest_g = nondet_u64();
    return s;
}

void check_input(void) {
    uint8_t packet[40];
    k_rhdr buf = {packet, 0};
    k_stack stack = {packet};
    k_loc loc = {"net_udp.k", 129};
    Cmd c = command(), out = {0};
    Header h = {0};
    uint32_t epoch = nondet_u32(), ack = nondet_u32(), mask = nondet_u32();
    encode_input(epoch, ack, mask, c, &buf, &stack, &loc);
    __CPROVER_assert(buf.len == 40 && stack.top == packet + 40, "U1: exact input length");
    __CPROVER_assert(little(packet + 28) == (uint32_t)c.move_x_g &&
                     little(packet + 32) == (uint32_t)c.move_z_g, "U1: signed wire bytes");
    bool ok = decode_input(packet, buf.len, &h, &out, &loc);
    __CPROVER_assert(ok == (epoch != 0 && c.seq_g != 0), "U1: input admission");
    __CPROVER_assert(!ok || (
        h.epoch_g == epoch && h.ack_g == ack && h.ack_bits_g == (mask & 0xfffffu) &&
        out.seq_g == c.seq_g && out.tick_g == c.tick_g && out.buttons_g == c.buttons_g &&
        out.move_x_g == limit(c.move_x_g, 20000) && out.move_z_g == limit(c.move_z_g, 20000)),
        "U1: clamped signed input round trip");
}

void check_snapshot(void) {
    uint8_t packet[56];
    k_rhdr buf = {packet, 0};
    k_stack stack = {packet};
    k_loc loc = {"net_udp.k", 156};
    State s = initial(), out = {0};
    Header h = {0};
    uint32_t seq = nondet_u32(), ack = nondet_u32(), mask = nondet_u32();
    encode_snapshot(seq, ack, mask, s, &buf, &stack, &loc);
    __CPROVER_assert(buf.len == 56 && stack.top == packet + 56, "U2: exact snapshot length");
    __CPROVER_assert(little(packet + 32) == (uint32_t)s.pos_x_mm_g &&
                     little(packet + 36) == (uint32_t)s.pos_z_mm_g &&
                     little(packet + 40) == (uint32_t)s.vel_x_mm_g &&
                     little(packet + 44) == (uint32_t)s.vel_z_mm_g, "U2: signed wire bytes");
    bool ok = decode_snapshot(packet, buf.len, &h, &out, &loc);
    __CPROVER_assert(ok == (s.epoch_g != 0 && seq != 0), "U2: snapshot admission");
    __CPROVER_assert(!ok || (
        h.seq_g == seq && h.ack_g == ack && h.ack_bits_g == (mask & 0xfffffu) &&
        out.epoch_g == s.epoch_g && out.tick_g == s.tick_g && out.ack_seq_g == s.ack_seq_g &&
        out.pos_x_mm_g == s.pos_x_mm_g && out.pos_z_mm_g == s.pos_z_mm_g &&
        out.vel_x_mm_g == s.vel_x_mm_g && out.vel_z_mm_g == s.vel_z_mm_g &&
        out.digest_g == s.digest_g), "U2: signed snapshot round trip");
}

void check_step(void) {
    State s = initial(), next = s;
    Cmd c = command();
    k_loc loc = {"net_udp.k", 189};
    step_entity(&next, c, &loc);
    int64_t vx = (7 * s.vel_x_mm_g + 3 * limit(c.move_x_g, 20000)) / 10;
    int64_t vz = (7 * s.vel_z_mm_g + 3 * limit(c.move_z_g, 20000)) / 10;
    int64_t x = limit(s.pos_x_mm_g + (16 * vx) / 1000, 1000000);
    int64_t z = limit(s.pos_z_mm_g + (16 * vz) / 1000, 1000000);
    __CPROVER_assert(next.tick_g == s.tick_g + 1u && next.epoch_g == s.epoch_g &&
                     next.ack_seq_g == s.ack_seq_g, "U3: step metadata and tick wrap");
    __CPROVER_assert(next.vel_x_mm_g == vx && next.vel_z_mm_g == vz &&
                     next.pos_x_mm_g == x && next.pos_z_mm_g == z, "U3: fixed step values");
    __CPROVER_assert(next.vel_x_mm_g >= INT32_MIN && next.vel_x_mm_g <= INT32_MAX &&
                     next.vel_z_mm_g >= INT32_MIN && next.vel_z_mm_g <= INT32_MAX &&
                     next.pos_x_mm_g >= -1000000 && next.pos_x_mm_g <= 1000000 &&
                     next.pos_z_mm_g >= -1000000 && next.pos_z_mm_g <= 1000000,
                     "U3: next snapshot representability");
    uint64_t d = s.digest_g ? s.digest_g : UINT64_C(14695981039346656037);
    d = (d ^ (uint64_t)next.pos_x_mm_g) * UINT64_C(1099511628211);
    d = (d ^ (uint64_t)next.pos_z_mm_g) * UINT64_C(1099511628211);
    d = (d ^ c.buttons_g) * UINT64_C(1099511628211);
    __CPROVER_assert(next.digest_g == d, "U3: signed position update");
}
