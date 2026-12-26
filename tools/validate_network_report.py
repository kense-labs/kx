#!/usr/bin/env python3
"""Fail-closed validation for the live 64-client UDP pressure report."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path


def fail(message: str) -> int:
    print(f"network gate failed: {message}", file=sys.stderr)
    return 2


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report", required=True, type=Path)
    args = parser.parse_args()
    try:
        report = json.loads(args.report.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return fail(f"cannot read report: {exc}")

    if report.get("schema") != "kx.v4.network.v1":
        return fail("schema must be kx.v4.network.v1")
    if report.get("status") != "measured":
        return fail("status must be measured")
    required = (
        "clients", "wire_packets", "dropped_packets", "accepted_packets",
        "rejected_packets", "reordered_pairs", "duplicate_batches",
        "jitter_max_ms", "loss_bps", "snapshot_delta_actors",
        "replication_schema_version", "replication_packets",
        "replication_fields", "replication_bytes", "replication_acks",
        "replication_schema_negotiated", "replication_schema_rejects",
        "replication_schema_negotiated", "replication_schema_rejects",
        "travel_epoch", "handles_end",
    )
    values = {}
    for name in required:
        value = report.get(name)
        if isinstance(value, bool) or not isinstance(value, int):
            return fail(f"missing integer field: {name}")
        if value < 0:
            return fail(f"negative field: {name}")
        values[name] = value
    if values["clients"] != 64:
        return fail("clients must equal 64")
    if values["wire_packets"] <= 600:
        return fail("wire_packets must exceed 600")
    if values["dropped_packets"] <= 0 or values["reordered_pairs"] <= 0:
        return fail("loss and reordering evidence are required")
    if values["duplicate_batches"] <= 0 or values["jitter_max_ms"] <= 0:
        return fail("duplicate and jitter evidence are required")
    if values["accepted_packets"] <= 500 or values["rejected_packets"] < 8:
        return fail("pressure acceptance and rejection floors are not met")
    if values["loss_bps"] <= 0 or values["loss_bps"] > 10000:
        return fail("loss_bps must be within 0..10000")
    if values["accepted_packets"] + values["rejected_packets"] != values["wire_packets"]:
        return fail("accepted plus rejected packets must equal wire packets")
    if values["snapshot_delta_actors"] != 1:
        return fail("spatial delta must contain exactly one near actor")
    if values["replication_schema_version"] != 1:
        return fail("replication schema version must equal 1")
    if values["replication_packets"] < 2 or values["replication_acks"] != values["replication_packets"]:
        return fail("replication packets must be acknowledged exactly once")
    if values["replication_fields"] < 5 or values["replication_bytes"] <= 0:
        return fail("replication field-mask evidence is missing")
    if values["replication_schema_negotiated"] != 1 or values["replication_schema_rejects"] <= 0:
        return fail("schema negotiation success and rejection evidence are required")
    if values["replication_schema_negotiated"] != 1 or values["replication_schema_rejects"] <= 0:
        return fail("schema negotiation success and incompatible-peer rejection are required")
    if values["travel_epoch"] != 2:
        return fail("seamless travel epoch must advance to 2")
    if values["handles_end"] != 0:
        return fail("handles_end must be zero")
    print(f"ok network gate clients=64 wire={values['wire_packets']} handles=0")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
