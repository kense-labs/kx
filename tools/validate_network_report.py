#!/usr/bin/env python3
"""Reconstruct the live 64-client UDP pressure report from its tick trace."""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from pathlib import Path

CLIENTS, TICKS, HZ = 64, 600, 60


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def unique_object(pairs):
    obj = dict(pairs)
    require(len(obj) == len(pairs), "duplicate JSON key")
    return obj


def invalid_number(value):
    raise ValueError(f"invalid number {value}")


def read_report(path):
    return json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object,
                      parse_constant=invalid_number, parse_float=invalid_number)


def nat(value):
    return type(value) is int and 0 <= value < 2**63


def expect(obj, **fields):
    for key, expected in fields.items():
        value = obj.get(key)
        require(nat(value) and value == expected, f"expected {key}={expected}")


def vector(row, length):
    return isinstance(row, list) and len(row) == length and all(map(nat, row))


def check_inputs(report):
    # Two scheduled inputs per client plus a duplicated batch per tick.
    drops = pairs = 0
    for tick in range(1, 9):
        for cid in range(CLIENTS):
            a = (cid + tick) % 5 == 0
            b = (3 * cid + tick) % 7 == 0
            drops += int(a) + int(b)
            pairs += not (a or b)
    attempted = 8 * (2 * CLIENTS + 2)
    wire = attempted - drops
    expect(report, clients=CLIENTS, impairment_seed=37, wire_packets=wire,
           dropped_packets=drops, accepted_packets=wire - 8, rejected_packets=8,
           reordered_pairs=pairs, duplicate_batches=8, loss_bps=drops * 10000 // attempted,
           jitter_max_ms=max(t * 37 % 101 for t in range(1, 9)), snapshot_delta_actors=1,
           replication_schema_version=1, replication_schema_negotiated=1,
           replication_schema_rejects=CLIENTS, travel_epoch=2, handles_end=0)


def lane(tick, cid):
    if 4 <= tick <= 598 and not 299 <= tick <= 302:
        return (tick + cid) % 32
    return -1


def check_schedule(soak):
    expect(soak, ticks=TICKS, tick_hz=HZ, negotiated=CLIENTS)
    ports = soak.get("ports")
    server = soak.get("server_port")
    require(vector(ports, CLIENTS) and nat(server), "missing client or server ports")
    require(len(set(ports + [server])) == CLIENTS + 1 and
            all(0 < port <= 65535 for port in ports + [server]), "invalid or reused UDP port")
    frames, end = soak.get("frames"), soak.get("elapsed_ns")
    require(isinstance(frames, list) and len(frames) == TICKS and nat(end), "incomplete soak")
    previous = -1
    for i, frame in enumerate(frames):
        require(isinstance(frame, list) and len(frame) == CLIENTS + 2, f"tick {i+1} missing peers")
        start, epoch = frame[:2]
        require(nat(start) and previous < start < end and start >= i * 10**9 // HZ,
                f"invalid clock at tick {i+1}")
        require(nat(epoch) and epoch == (1 if i < 300 else 2), f"invalid travel at tick {i+1}")
        previous = start
    return frames, end


def check_fragments(report, frames):
    group = report.get("fragments")
    require(isinstance(group, dict), "missing fragment run")
    expect(group, epoch=2, negotiated=CLIENTS, expired=CLIENTS, recovered=CLIENTS)
    wait = group.get("wait_ns")
    require(nat(wait) and wait >= 8 * 10**9 // HZ, "deadline not reached")
    # A fragment has an 18-byte header, 64 records and one stop bit.
    full = 18 + (64 * (13 + 48 + 47 + 10 + 16) + 1 + 7) // 8
    changed = 18 + (64 * (13 + 10 + 16) + 1 + 7) // 8
    routes = ((3, 1, 1, 0, 2), (2, 3, 0, 1), (1, 0, 3, 2))
    rounds = group.get("rounds")
    require(isinstance(rounds, list) and len(rounds) == sum(map(len, routes)),
            "expected loss, retry and re-ACK rounds")
    cursor = pages = octets = commits = acks = reacks = 0
    bases = [sample[5] for sample in frames[-1][2:]]
    for attempt, route in enumerate(routes):
        seen = 0
        for step, page in enumerate(route):
            row = rounds[cursor]
            cursor += 1
            tick = 600 if attempt == 0 and step < 4 else 608 + attempt
            require(isinstance(row, list) and len(row) == CLIENTS + 3 and
                    vector(row[:3], 3) and row[:3] == [attempt, page, tick],
                    f"unexpected fragment order at round {cursor}")
            seen = 0 if tick == 608 else seen | (1 << page)
            complete = seen == 15
            applied = 256 if complete and attempt == 1 else 0
            acknowledged = complete and attempt == 2
            committed = applied > 0 or attempt == 2
            for cid, sample in enumerate(row[3:]):
                base = bases[cid]
                expected = [full, seen, applied, 128 if complete else 0,
                            base + committed, base + acknowledged, 10 if committed else 600]
                require(vector(sample, 7) and sample == expected,
                        f"fragment mismatch at round {cursor} peer {cid}")
                pages += 1
                octets += sample[0]
                commits += sample[2] > 0
                reacks += sample[2] == 0 and sample[3] > 0
                acks += sample[5] > base
    expect(group, pages=pages, received_bytes=octets, packed_bytes=CLIENTS * 4 * full,
           fields=CLIENTS * 256 * 4, commits=commits, acks=acks, reacks=reacks)
    travel = group.get("travel")
    require(isinstance(travel, list) and len(travel) == 2, "missing consecutive travel")
    rejected = 0
    for epoch, row in enumerate(travel, 3):
        require(isinstance(row, list) and len(row) == CLIENTS + 1 and nat(row[0]) and row[0] == epoch,
                f"unexpected travel epoch {epoch}")
        for cid, sample in enumerate(row[1:]):
            # Large update, then the health mutation that arrived during loss.
            base = bases[cid] + 2 + (epoch - 3)
            rejected += 2  # old session datagram and old Iris epoch
            expected = [base, 4 * changed, 256, base + 1, epoch * 100 + 255,
                        epoch * 1000 + 255, rejected]
            require(vector(sample, 7) and sample == expected,
                    f"travel mismatch at epoch {epoch} peer {cid}")


def check_reconnect(report):
    link = report.get("reconnect")
    require(isinstance(link, dict), "missing reconnect run")
    expect(link, slot=62, epoch=4, start=TICKS, end=TICKS + 64)
    elapsed = link.get("elapsed_ns")
    require(nat(elapsed) and elapsed >= 64 * 10**9 // HZ, "retry intervals not observed")
    cycles = link.get("cycles")
    require(isinstance(cycles, list) and len(cycles) == 2, "missing reconnect generation")
    ports = report["soak"]["ports"].copy()
    server = report["soak"]["server_port"]
    # Continue the actual per-peer sequence histories through both retirements.
    bases = [sample[3] for sample in report["fragments"]["travel"][-1][1:]]
    for generation, cycle in enumerate(cycles, 1):
        require(isinstance(cycle, dict), "invalid reconnect cycle")
        start = TICKS + (generation - 1) * 32
        expect(cycle, generation=generation, old_port=ports[62], retired=start + 32,
               offline=63, restored=64, dirty=256)
        port = cycle.get("port")
        require(nat(port) and 0 < port <= 65535 and port not in ports and port != server,
                "client socket not replaced")
        ports[62] = port
        attempts = cycle.get("attempts")
        require(isinstance(attempts, list) and len(attempts) == 4, "retry budget mismatch")
        for index, sample in enumerate(attempts):
            if generation == 1:
                # The first single packet applied. All four ACKs were suppressed.
                result = [12, int(index == 0), 72, 0, bases[62] + 1, bases[62]]
            else:
                # No complete update while the final page was missing.
                result = [4 * (331 + 12), 0, 0, 7, bases[62], bases[62]]
            require(vector(sample, 8) and sample == [index, start + 8 * index] + result,
                    f"generation {generation} attempt {index} mismatch")
        full, compact = cycle.get("snapshot"), cycle.get("compact")
        require(vector(full, 4) and full == [256, 4 * (1091 + 12), 505 + 10 * generation, 1],
                "incomplete snapshot or offline change lost")
        require(vector(compact, 4) and compact == [4, 4 + 12, 700 + generation, 2],
                "compact update lost or misframed")
        peers = cycle.get("peers")
        require(isinstance(peers, list) and len(peers) == CLIENTS - 1, "peer isolation trace missing")
        for cid in range(CLIENTS):
            if cid == 62:
                bases[cid] = compact[3]
                continue
            sample = peers[cid if cid < 62 else cid - 1]
            base = bases[cid]
            require(vector(sample, 6) and sample ==
                    [cid, ports[cid], base, base + 6, base + 6, 700 + generation],
                    f"reconnect disrupted peer {cid}")
            bases[cid] += 6
    grace = link.get("grace")
    sent = link["end"] + 3 * 8
    require(vector(grace, 8) and grace == [sent, sent + 7, sent + 8, 1, 2, 3, CLIENTS, 703],
            "final ACK did not preserve its generation")


def validate(report):
    require(isinstance(report, dict) and report.get("schema") == "kx.v4.network.v1" and
            report.get("status") == "measured", "expected measured kx.v4.network.v1")
    check_inputs(report)
    soak = report.get("soak")
    require(isinstance(soak, dict), "missing soak")
    frames, end = check_schedule(soak)
    totals = Counter()
    for cid in range(CLIENTS):
        ack = prev_size = prev_rtt = 0
        for t, frame in enumerate(frames, 1):
            sample = frame[cid + 2]
            where = f"tick {t} peer {cid}"
            require(vector(sample, 7), f"invalid sample at {where}")
            mode, prior = lane(t, cid), lane(t - 1, cid)
            retry = prior in (0, 16)
            base, seq = ack, ack + 1
            compact = cid % 2 == 0 and 2 <= seq <= 127
            # First spawn has two complete objects. Tick 2 has position +
            # health. A health-only packet is 32 bits compact or 96 full.
            size = 43 if t == 1 else (18 if t == 2 else 12) - 8 * compact
            applied = 0 if mode == 0 or prior == 16 else (2 if t == 1 else 1)
            received = 0 if mode == 0 else size
            hp = t - int(retry or mode == 0)
            if mode not in (0, 16):
                ack = seq
            require(sample[:6] == [seq, base, received, applied, hp, ack],
                    f"delivery mismatch at {where}")
            ns = sample[6]
            stop = frames[t][0] if t < TICKS else end
            if ack == seq:
                require(0 < ns <= stop - frame[0], f"invalid round trip at {where}")
                totals["acks"] += 1
                totals["rtt_sum_ns"] += ns
                totals["rtt_max_ns"] = max(totals["rtt_max_ns"], ns)
                if prev_rtt:
                    totals["rtt_jitter_max_ns"] = max(totals["rtt_jitter_max_ns"], abs(ns - prev_rtt))
                prev_rtt = ns
            else:
                require(ns == 0, f"round trip without ACK at {where}")
            if not retry:
                totals["packets"] += 1
                totals["fields"] += 8 if t == 1 else (2 if t == 2 else 1)
                totals["bytes"] += size
                totals["compact"] += compact
            totals["retries"] += retry
            totals["reacks"] += prior == 16
            totals["data_drops"] += mode == 0
            totals["ack_drops"] += mode == 16
            totals["duplicates"] += mode == 8
            totals["late_rejected"] += mode == 24
            totals["snapshot_bytes"] += received + (received if mode == 8 else prev_size if mode == 24 else 0)
            totals["max_tick_lag"] = max(totals["max_tick_lag"], t - hp)
            prev_size = received
        require(ack == seq and hp == TICKS, f"peer {cid} did not converge")
    require(totals["acks"] == totals["packets"], "unacknowledged deltas")
    expect(report, **{"replication_" + name: totals.pop(name)
                      for name in ("acks", "packets", "fields", "bytes")})
    expect(soak, **totals)
    check_fragments(report, frames)
    check_reconnect(report)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", required=True, type=Path)
    args = parser.parse_args()
    try:
        report = read_report(args.report)
        validate(report)
    except (OSError, ValueError, RecursionError) as exc:
        print(f"network gate failed: {exc}", file=sys.stderr)
        return 2
    print(f"ok network gate clients=64 wire={report['wire_packets']} handles=0 "
          f"ticks={TICKS} acks={report['replication_acks']} fragments={report['fragments']['pages']} reconnects=2")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
