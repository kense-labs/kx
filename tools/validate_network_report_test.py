#!/usr/bin/env python3
"""Mutation checks for a measured network-pressure report."""

import argparse
from pathlib import Path
from tempfile import TemporaryDirectory

import validate_network_report as gate


def reject(label, check, *args):
    try:
        check(*args)
    except ValueError:
        return
    raise SystemExit(f"network gate accepted invalid report: {label}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", required=True, type=Path)
    args = parser.parse_args()
    report = gate.read_report(args.report)
    gate.validate(report)
    soak = report["soak"]
    frames = soak["frames"]
    cases = [
        (report, "status", "pending"), (report, "soak", None),
        (report, "clients", 63), (report, "handles_end", False),
        (report, "loss_bps", 2023), (report, "reordered_pairs", 512),
        (report, "replication_packets", 2), (report, "replication_schema_negotiated", True),
        (report, "replication_schema_rejects", 63), (report, "replication_acks", 36035),
        (report, "replication_fields", 36547), (report, "replication_bytes", 402543),
        (soak, "negotiated", 63), (soak, "ports", [soak["server_port"]] + soak["ports"][1:]),
        (soak["ports"], 63, soak["ports"][0]), (soak, "frames", frames[:-1]),
        (frames, 300, frames[300][:-1]), (frames[299], 1, 2), (frames[300], 1, 1),
        (frames[101], 0, frames[100][0]), (soak, "elapsed_ns", frames[-1][0]),
        (frames[0][2], 0, True), (frames[0][2], 1, -1),
        (frames[2][2], 2, 12), (frames[2][3], 2, 4), (frames[135][2], 2, 4),
        (frames[3][30], 2, 4),     # downlink was suppressed
        (frames[3][14], 5, 4),     # ACK was suppressed
        (frames[4][14], 3, 1),     # exact retry must only re-ACK
        (frames[4][30], 4, 5),     # retry still carries the previous update
        (frames[400][17], 1, 0), (frames[-1][-1], 4, 599),
        (frames[0][2], 6, 0), (frames[-1][-1], 6, soak["elapsed_ns"]),
        (frames[3][30], 6, 1),
    ]
    for name in ("data_drops", "ack_drops", "retries", "reacks", "compact", "duplicates",
                 "late_rejected", "max_tick_lag", "snapshot_bytes", "rtt_max_ns",
                 "rtt_sum_ns", "rtt_jitter_max_ns"):
        cases.append((soak, name, soak[name] + 1))
    group = report["fragments"]
    rounds = group["rounds"]
    travel = group["travel"]
    cases.extend([
        (report, "fragments", None), (group, "negotiated", 63), (group, "expired", 0),
        (group, "wait_ns", 8 * 10**9 // 60 - 1), (group, "rounds", rounds[:-1]),
        (rounds, 0, rounds[0][:-1]), (rounds[0], 0, False), (rounds[1], 1, 2),
        (rounds[4], 2, 607), (rounds[2][3], 1, 14), (rounds[3][3], 2, 64),
        (rounds[4][3], 1, 15), (rounds[4][3], 3, 128), (rounds[5][3], 0, 1090),
        (rounds[6][3], 6, 10), (rounds[7][3], 4, rounds[8][3][4]),
        (rounds[8][3], 5, rounds[8][3][4]), (rounds[8][-1], 2, 255),
        (rounds[12][3], 2, 256), (rounds[12][-1], 3, 0), (group, "travel", travel[:1]),
        (travel[1], 0, 3), (travel[0][1], 0, 0), (travel[0][2], 1, 331),
        (travel[1][-1], 4, 555), (travel[1][-1], 6, 255),
    ])
    for key in ("received_bytes", "packed_bytes", "fields", "pages", "commits", "acks", "reacks", "recovered"):
        cases.append((group, key, group[key] - 1))
    link = report["reconnect"]
    first, second = link["cycles"]
    cases.extend([
        (report, "reconnect", None), (link, "slot", 0), (link, "epoch", 3), (link, "end", 663),
        (link, "elapsed_ns", 64 * 10**9 // 60 - 1), (link, "cycles", [first]),
        (first, "port", first["old_port"]), (second, "port", soak["server_port"]),
        (second, "old_port", 0), (second, "generation", 1), (first, "retired", 631),
        (second, "offline", 64), (second, "restored", 65), (second, "dirty", 255),
        (first, "attempts", first["attempts"][:3]), (first["attempts"][0], 3, True),
        (first["attempts"][2], 3, 1), (first["attempts"][3], 1, 625),
        (second["attempts"][0], 5, 15), (second["attempts"][3], 7, 3),
        (first["snapshot"], 0, 255), (second["snapshot"], 1, 4364),
        (second["snapshot"], 2, 515), (first["snapshot"], 3, 2),
        (first["compact"], 0, 12), (second["compact"], 1, 4),
        (second["compact"], 2, 701), (first["compact"], 3, 1),
        (first, "peers", first["peers"][:-1]), (second["peers"][0], 1, second["port"]),
        (second["peers"][-1], 0, 62), (second["peers"][31], 4, 0),
        (link["grace"], 1, 696), (link["grace"], 3, 2), (link["grace"], 4, 3),
        (link["grace"], 6, 63),
    ])
    for i, (obj, key, bad) in enumerate(cases):
        saved = obj[key]
        obj[key] = bad
        reject(f"{i} field {key}", gate.validate, report)
        obj[key] = saved
    gate.validate(report)
    with TemporaryDirectory() as directory:
        path = Path(directory) / "invalid.json"
        invalid = ['{"ack":0,"ack":1}', '{"nested":{"k":1,"k":2}}', 'NaN', 'Infinity', '4.0', '{']
        for raw in invalid:
            path.write_text(raw, encoding="utf-8")
            reject(raw, gate.read_report, path)
    print(f"ok network gate measured trace plus {len(cases) + len(invalid)} rejected mutations")


if __name__ == "__main__":
    main()
