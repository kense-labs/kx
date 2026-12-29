/* Additional generated-C checks for the dedicated server. Each "cover:"
 * sentinel must fail with a concrete witness. No other failure is allowed. */
#include <stdint.h>
#include <stdbool.h>
#include <limits.h>
#include <string.h>
#define K_LIKELY(x) (x)
#define K_UNLIKELY(x) (x)
#define k_abort(c,f,l) __CPROVER_assert(0, "K runtime trap")
#define k_idxfail(i,n,f,l) __CPROVER_assert(0, "K array bound")
#define k_ovf(a,op,b,ty,f,l) __CPROVER_assert(0, "K signed overflow")
#define k_ovf_neg(a,ty,f,l) __CPROVER_assert(0, "K negation overflow")
#define k_divfail(f,l) __CPROVER_assert(0, "K zero divisor")
#define k_divovf(f,l) __CPROVER_assert(0, "K division overflow")
#define K_UNREACHABLE(f,l) __CPROVER_assert(0, "K unreachable")
#define K_RANGE(v,lo,hi,t,f,l) (__CPROVER_assert((v) >= (lo) && (v) <= (hi), "K range cast"), (v))
#define k_stack_check_large(t,n) __CPROVER_assert(0, "K unexpected large write")
#include "extracted.h"

int64_t nondet_i64(void);
uint32_t nondet_u32(void);
uint8_t nondet_u8(void);
bool nondet_bool(void);
static const k_loc loc = {"iris",1};
static Delivery pending;

static void init_stacks(void) {
    static Delivery temp;
    static Pages pages;
    k_stks[0].top = (uint8_t *)&temp;
    k_stks[1].top = (uint8_t *)&pages;
}

void check_deadline(void) {
    int64_t conn = nondet_i64(), tick = nondet_i64(), now = nondet_i64();
    uint32_t id = (uint32_t)conn & 63, gen = nondet_u32();
    uint32_t sent = nondet_u32(), ack = nondet_u32(), next = nondet_u32();
    bool group = nondet_bool(), closed = nondet_bool();
    generation_g.e[id] = nondet_u32();
    closed_g.e[id] = closed;
    last_sent_sequence_g.e[id] = sent;
    last_ack_sequence_g.e[id] = ack;
    next_sequence_g.e[id] = next;
    fragment_pending_g.e[id] = group;
    pending.conn_g = nondet_i64();
    pending.generation_g = nondet_u32();
    pending.sequence_g = nondet_u32();
    pending.page_mask_g = nondet_u32();
    pending.retries_g = nondet_i64();
    int64_t prior = pending.final_send_tick_g = nondet_i64();
    bool bound = conn == id && !closed && gen == generation_g.e[id];
    bool idle = pending.sequence_g == 0;
    bool live = pending.conn_g == conn && pending.generation_g == gen &&
                pending.sequence_g == sent && ack < sent && group == !!pending.page_mask_g;
    bool owns = bound && (idle ? (!group && ack == sent) : live);
    bool retry = iris_can_retry(pending.sequence_g, sent, ack, pending.retries_g, &loc);
    __CPROVER_assert(retry == (ack < sent && pending.sequence_g == sent &&
                     (uint64_t)pending.retries_g < 3), "I1: at most three retries");
    __CPROVER_assert(iris_owns_delivery(STATE_ARGS,conn,gen,&pending,&loc) == owns,
                     "I1: only the live slot owns the delivery");
    bool mark = iris_mark_final_send(STATE_ARGS,conn,gen,&pending,tick,&loc);
    bool first = owns && !idle && pending.retries_g == 3 && tick >= 0 && prior < 0;
    __CPROVER_assert(mark == first && pending.final_send_tick_g == (first ? tick : prior),
                     "I1: grace starts once on the final send");
    if (mark) {
        bool again = iris_mark_final_send(STATE_ARGS,conn,gen,&pending,now,&loc);
        __CPROVER_assert(!again && pending.final_send_tick_g == tick, "I1: no deadline extension");
    }
    int64_t start = first ? tick : prior;
    bool due = start >= 0 && now >= 0 && (uint64_t)now >= (uint64_t)start + 8;
    bool retire = iris_exhausted(STATE_ARGS,conn,gen,&pending,now,&loc);
    __CPROVER_assert(retire == (owns && now >= 0 && (idle ? (!next && ack == UINT32_MAX)
                     : pending.retries_g == 3 && due)), "I1: no early retirement or wrap");
    __CPROVER_assert(!(retire && idle), "cover: sequence exhausted");
    __CPROVER_assert(!(mark && retire && group && id == 63), "cover: final group expired on last slot");
    __CPROVER_assert(!(mark && !retire && now >= 0 && (uint64_t)now == (uint64_t)tick + 7),
                     "cover: last tick for ACK");
    __CPROVER_assert(!(retry && owns && pending.retries_g == 2), "cover: final retry available");
    __CPROVER_assert(!(gen != generation_g.e[id] && !retire && conn == id && live),
                     "cover: stale generation with matching sequence");
}

// Reopen a retired, in-flight link. The unmodified 256-row production
// loop also runs here. check_fields separately proves its per-row effect.
void check_rejoin(void) {
    init_stacks();
    uint32_t id = nondet_u32() & 63, peer = nondet_u32() & 63;
    uint32_t gen = nondet_u32(), requested = nondet_u32();
    uint32_t sent = nondet_u32();
    if (!sent) sent = 1;

    generation_g.e[peer] = nondet_u32();
    last_ack_sequence_g.e[peer] = nondet_u32();
    last_sent_sequence_g.e[peer] = nondet_u32();
    closed_g.e[peer] = nondet_bool();
    generation_g.e[id] = gen;
    closed_g.e[id] = 0;
    last_ack_sequence_g.e[id] = sent - 1;
    baseline_sequence_g.e[id] = sent - 1;
    last_sent_sequence_g.e[id] = sent;
    next_sequence_g.e[id] = sent + 1u;
    fragment_epoch_g.e[id] = 4;
    compact_v1_g.e[id] = 1;
    peer_schema_g.e[id] = 1;
    fragment_pending_g.e[id] = nondet_bool();
    pending.conn_g = id;
    pending.generation_g = gen;
    pending.page_mask_g = fragment_pending_g.e[id] ? 15 : 0;
    pending.sequence_g = sent;
    pending.final_send_tick_g = nondet_i64();
    uint32_t other_gen = generation_g.e[peer], other_ack = last_ack_sequence_g.e[peer];
    uint32_t other_sent = last_sent_sequence_g.e[peer];
    bool other_closed = closed_g.e[peer];
    bool closed = iris_close_link(STATE_ARGS,id,gen,&pending,0,&loc);
    __CPROVER_assert(closed && closed_g.e[id] && generation_g.e[id] == gen &&
        !next_sequence_g.e[id] && !last_sent_sequence_g.e[id] && !last_ack_sequence_g.e[id] &&
        !baseline_sequence_g.e[id] && !fragment_pending_g.e[id] && !fragment_epoch_g.e[id] &&
        !compact_v1_g.e[id] && peer_schema_g.e[id] == -1, "I2: disconnect clears only the retired history");
    __CPROVER_assert(!pending.sequence_g && pending.conn_g == -1 && !pending.page_mask_g &&
        pending.final_send_tick_g == -1, "I2: no pending timer or fragment left");
    bool again = iris_close_link(STATE_ARGS,id,gen,&pending,0,&loc);
    __CPROVER_assert(!again, "I2: closed link cannot be released twice");
    bool opened = iris_reopen_link(STATE_ARGS,id,requested,&loc);
    bool valid = (uint64_t)requested == (uint64_t)gen + 1;
    __CPROVER_assert(opened == valid && closed_g.e[id] == !valid &&
        generation_g.e[id] == (valid ? requested : gen) && next_sequence_g.e[id] == valid &&
        !baseline_sequence_g.e[id] && peer_schema_g.e[id] == -1 && !compact_v1_g.e[id],
        "I2: one generation step without wrap or inherited negotiation");
    __CPROVER_assert(id == peer || (generation_g.e[peer] == other_gen &&
        last_ack_sequence_g.e[peer] == other_ack && last_sent_sequence_g.e[peer] == other_sent &&
        closed_g.e[peer] == other_closed), "I2: other connection history unchanged");
    __CPROVER_assert(!(valid && opened && peer == id && id == 63), "cover: reopen last connection");
    __CPROVER_assert(!(opened && peer != id && other_ack), "cover: occupied unrelated slot");
    __CPROVER_assert(!(opened && peer == id && gen == 0), "cover: first rejoin");
    __CPROVER_assert(!(gen == UINT32_MAX && !requested && !opened), "cover: generation exhausted");
}

void check_barrier(void) {
    bool clear = true;
    bool lone_fragment = true;
    for (uint32_t id = 0; id < 64; ++id) {
        last_sent_sequence_g.e[id] = nondet_u32();
        last_ack_sequence_g.e[id] = nondet_u32();
        fragment_pending_g.e[id] = nondet_bool();
        bool same = last_sent_sequence_g.e[id] == last_ack_sequence_g.e[id];
        clear &= same && !fragment_pending_g.e[id];
        lone_fragment &= same && (fragment_pending_g.e[id] == (id == 63));
    }
    bool ready = iris_travel_ready(STATE_ARGS,&loc);
    __CPROVER_assert(ready == clear, "I3: drain all 64 histories before travel");
    __CPROVER_assert(!ready, "cover: all histories confirmed");
    __CPROVER_assert(!(lone_fragment && !ready), "cover: fragment in final column");
    __CPROVER_assert(!(last_sent_sequence_g.e[0] != last_ack_sequence_g.e[0] && !ready),
                     "cover: outstanding single packet");
}

static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
        ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}
static uint32_t le16(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8);
}

// All byte strings of a full single or group receipt, with and without IRL1.
// The expected layout is independent of the K bitstream implementation.
static void receipt(bool group, bool resumed) {
    init_stacks();
    uint32_t id = nondet_u32() & 63, peer = nondet_u32() & 63;
    uint32_t gen = resumed ? nondet_u32() : 0;
    if (resumed && gen == 0) gen = 1;
    uint32_t seq = nondet_u32();
    if (!seq) seq = 1;
    uint32_t epoch = nondet_u32() & 65535;
    if (!epoch) epoch = 1;
    uint32_t mask = group ? nondet_u32() : 0;
    if (group && !mask) mask = 15;
    bool negotiated = nondet_bool();
    uint32_t base = seq - 1;
    schema_version_g = negotiated_schema_version_g = 1;
    schema_compatible_g = 1;
    peer_schema_g.e[id] = negotiated ? 1 : -1;
    last_ack_sequence_g.e[peer] = nondet_u32();
    baseline_sequence_g.e[peer] = nondet_u32();
    generation_g.e[id] = gen;
    last_sent_sequence_g.e[id] = pending.sequence_g = seq;
    last_ack_sequence_g.e[id] = baseline_sequence_g.e[id] = base;
    pending.baseline_g = group ? nondet_u32() : 0;
    bool canonical = !group || (pending.baseline_g == base && mask <= 15 && (mask & (mask - 1)));
    fragment_epoch_g.e[id] = pending.epoch_g = epoch;
    fragment_pending_g.e[id] = group;
    pending.conn_g = id;
    pending.generation_g = gen;
    pending.page_mask_g = mask;

    uint32_t prior = last_ack_sequence_g.e[peer], other = baseline_sequence_g.e[peer];
    BitWriter wire = {0};
    wire.error_g = nondet_bool();
    uint32_t n = (resumed ? 12 : 0) + (group ? 16 : 9);
    wire.bit_pos_g = nondet_i64();
    bool exact = wire.bit_pos_g == n * 8;
    for (uint32_t i = 0; i < n; ++i) wire.bytes_g.e[i] = nondet_u8();
    uint8_t *h = wire.bytes_g.e;
    uint8_t *body = h + (resumed ? 12 : 0);
    bool envelope = !resumed || (le32(h) == 0x314c5249 && h[4] == 3 && h[5] == id &&
                                  le16(h+6) == epoch && le32(h+8) == gen);
    bool payload = body[4] == id && (group ?
        (le32(body) == 0x31475249 && le16(body+5) == epoch && le32(body+7) == seq &&
         le32(body+11) == base && body[15] == mask) :
        (le32(body) == 0x31415249 && le32(body+5) == seq));
    bool ready = negotiated && canonical && !wire.error_g;
    bool valid = ready && exact && envelope && payload;
    bool ok = iris_accept_delivery_ack(STATE_ARGS,id,&pending,&wire,epoch,0,&loc);
    __CPROVER_assert(ok == valid, "I4: exact receipt match");
    __CPROVER_assert(last_ack_sequence_g.e[id] == (valid ? seq : base) &&
        baseline_sequence_g.e[id] == (valid ? seq : base) &&
        fragment_pending_g.e[id] == (group && !valid) &&
        pending.sequence_g == (valid ? 0 : seq), "I4: commit both watermarks once");
    __CPROVER_assert((peer == id || (last_ack_sequence_g.e[peer] == prior && baseline_sequence_g.e[peer] == other)),
        "I4: preserve other watermarks");
    __CPROVER_assert(!(ok && peer == id && seq == UINT32_MAX), "cover: matching last receipt");
    __CPROVER_assert(!(ok && peer != id && id == 63), "cover: confirm only last connection");
    __CPROVER_assert(!(ready && exact && envelope && !payload && !ok), "cover: rejected wrong body");
    __CPROVER_assert(!(ready && envelope && payload && wire.bit_pos_g == n*8 - 1 && !ok),
                     "cover: truncated last bit");
    __CPROVER_assert(!(ready && envelope && payload && wire.bit_pos_g == n*8 + 8 && !ok),
                     "cover: extra trailing byte");
    __CPROVER_assert(!(!negotiated && canonical && exact && !wire.error_g && payload && envelope && !ok),
                     "cover: unnegotiated schema");
    if (group) {
        __CPROVER_assert(!(negotiated && !wire.error_g && envelope && payload && exact &&
            pending.baseline_g != base && mask == 15 && !ok), "cover: stale local baseline");
    }
    if (resumed) {
        __CPROVER_assert(!(exact && payload && !ok && ready && gen > 1 && le32(h+8) == gen - 1 &&
            le32(h) == 0x314c5249 && h[4] == 3 && h[5] == id && le16(h+6) == epoch),
            "cover: prior generation with identical body");
    }
}

void check_ack(void) { receipt(false,true); }
void check_group(void) { receipt(true,true); }
void check_initial(void) { receipt(false,false); }
void check_initial_group(void) { receipt(true,false); }

// Arbitrary acknowledged and sent watermarks. A link that has been
// resumed cannot be retired through the original unwrapped ACK API.
void check_retire(void) {
    uint32_t id = nondet_u32() & 63, peer = nondet_u32() & 63;
    uint32_t gen = nondet_u32(), requested = nondet_u32(), sequence = nondet_u32();
    uint32_t sent = nondet_u32(), prior = nondet_u32();
    bool direct = nondet_bool(), group = nondet_bool();
    schema_version_g = negotiated_schema_version_g = 1;
    schema_compatible_g = 1;
    peer_schema_g.e[id] = 1;
    last_ack_sequence_g.e[peer] = nondet_u32();
    generation_g.e[id] = gen;
    closed_g.e[id] = nondet_bool();
    fragment_pending_g.e[id] = group;
    last_sent_sequence_g.e[id] = sent;
    last_ack_sequence_g.e[id] = baseline_sequence_g.e[id] = prior;
    uint32_t observer = last_ack_sequence_g.e[peer];
    bool valid = !closed_g.e[id] && sequence > prior && sequence == sent &&
        (direct ? (!group && !gen) : requested == gen);
    bool ok = direct ? iris_ack_conn_sequence(STATE_ARGS,id,sequence,&loc) :
        iris_retire_sequence(STATE_ARGS,id,sequence,requested,&loc);
    __CPROVER_assert(ok == valid, "I5: no raw bypass, duplicate or stale generation");
    __CPROVER_assert(last_ack_sequence_g.e[id] == (valid ? sent : prior) &&
        baseline_sequence_g.e[id] == (valid ? sent : prior) &&
        (id == peer || last_ack_sequence_g.e[peer] == observer),
        "I5: retire only matching watermarks");
    __CPROVER_assert(!(ok && direct && id == 63), "cover: original protocol confirmed");
    __CPROVER_assert(!(ok && !direct && gen && group), "cover: authorized group confirmed");
    __CPROVER_assert(!(!ok && sequence == prior && prior == sent && !closed_g.e[id] && requested == gen &&
        !direct), "cover: duplicate receipt rejected");
    __CPROVER_assert(!(!ok && direct && gen && !group && sent == sequence && sequence > prior &&
        !closed_g.e[id]), "cover: raw bypass rejected");
}

Object nondet_row(void);
void check_fields(void) {
    uint32_t index = nondet_u8(), id = nondet_u32() & 63, peer = nondet_u32() & 63;
    Object before = nondet_row();
    Object rejoined = before;
    Object retired = before;
    step_reopen_link(&rejoined,index,id,&loc);
    step_retire_sequence(&retired,index,id,&loc);
    uint32_t dirty = before.dirty_conn_g.e[peer], changed = before.changed_after_send_g.e[peer];
    uint32_t all = before.active_g ? 15 : 0;
    __CPROVER_assert(rejoined.dirty_conn_g.e[peer] == (peer == id ? all : dirty) &&
        rejoined.changed_after_send_g.e[peer] == (peer == id ? 0 : changed),
        "I6: rebuild all and only live fields for one connection");
    __CPROVER_assert(retired.dirty_conn_g.e[peer] == (peer == id ? changed : dirty) &&
        retired.changed_after_send_g.e[peer] == changed, "I6: preserve post-send edits only for the ACK owner");
    __CPROVER_assert(!(id == peer && index == 255 && all && dirty != all), "cover: last live row");
    __CPROVER_assert(!(id == peer && !all && dirty && changed), "cover: retired object");
    __CPROVER_assert(!(id != peer && changed != dirty && changed), "cover: other connection edits");
    __CPROVER_assert(!(id == peer && changed && !dirty), "cover: mutation in flight");
}
