#!/usr/bin/env python3
"""Validate one KX M0 stdout capture and report measured frame timings."""

import argparse
import json
import re
import sqlite3
import sys
from contextlib import closing
from pathlib import Path


BACKENDS = {1: "Metal", 2: "D3D12", 3: "Vulkan"}
TARGET_NS = 1_000_000_000 / 120
INIT_PRESENTS, DRAIN = 2, 8
FIELDS = {
    "kx_m0_begin": "backend width height mode",
    "kx_m0_frame": "index serial width height elapsed_ns gpu_ns present_ns",
    "kx_m0_end": "frames handles",
}


def summary(values):
    ordered = sorted(values)
    n = len(ordered)
    if not n:
        return None
    mean = sum(ordered) / n
    return {
        "count": n, "mean": mean, "mean_minus_target": mean - TARGET_NS,
        **{f"p{p}": ordered[(p * n - 1) // 100] for p in (50, 95, 99)},
        "max": ordered[-1],
    }


def parse(lines, *, width, height, frames, backend, mode, trace=False):
    if min(width, height, frames) < 1 or backend not in BACKENDS or mode not in ("profile", "check"):
        raise ValueError("invalid expected capture settings")
    expected = dict(width=width, height=height, backend=backend, mode=mode)
    samples, intervals = [], []
    started = ended = drained = False
    serial, last_present = 0, -1
    for number, line in enumerate(lines, 1):
        line = line.strip()
        if trace and line.startswith("KX trace"):
            if started or drained or line != f"KX trace drain={DRAIN}":
                raise ValueError(f"line {number}: unexpected trace drain")
            drained = True
            continue
        if not line.startswith("kx_m0_"):
            continue
        kind, *tokens = line.split()
        row = {}
        for token in tokens:
            key, _, value = token.partition("=")
            pattern = r"check|profile" if key == "mode" else r"-1|[0-9]+"
            if key in row or not re.fullmatch(pattern, value):
                raise ValueError(f"line {number}: invalid or repeated field {token}")
            row[key] = value if key == "mode" else int(value)
        if kind not in FIELDS or row.keys() != set(FIELDS[kind].split()):
            raise ValueError(f"line {number}: invalid record or fields for {kind}")
        if kind == "kx_m0_begin":
            if trace and not drained:
                raise ValueError("missing trace drain declaration")
            if started or row != expected:
                raise ValueError(f"line {number}: duplicate or mismatched capture header")
            started = True
        elif not started or ended:
            raise ValueError(f"line {number}: unexpected {kind} outside capture")
        elif kind == "kx_m0_end":
            if row != dict(frames=frames, handles=0) or len(samples) != frames:
                raise ValueError(f"line {number}: frame count mismatch or live handles")
            ended = True
        else:
            if row["index"] != len(samples) or len(samples) >= frames or row["serial"] <= serial:
                raise ValueError(f"line {number}: invalid frame index or serial")
            if (row["width"], row["height"]) != (width, height) or row["elapsed_ns"] <= 0:
                raise ValueError(f"line {number}: invalid resolution or CPU wall duration")
            present = row["present_ns"]
            if present != -1:
                if present <= last_present:
                    raise ValueError(f"line {number}: non-increasing presentation timestamp")
                if samples and samples[-1]["present_ns"] != -1:
                    intervals.append(present - last_present)
                last_present = present
            samples.append(row)
            serial = row["serial"]
    if not ended:
        raise ValueError("missing or incomplete capture")

    elapsed = [s["elapsed_ns"] for s in samples]
    return {
        "schema": "kx.m0.frames.v1", **expected, "backend_name": BACKENDS[backend],
        "frame_count": frames, "handles_end": 0, "samples": samples,
        "target_frame_ns": TARGET_NS, "percentile_method": "nearest_rank",
        "wall_ns": summary(elapsed),
        "gpu_ns": summary(s["gpu_ns"] for s in samples if s["gpu_ns"] != -1),
        "present_interval_ns": summary(intervals),
        "wall_throughput_frames_per_s": frames * 1e9 / sum(elapsed),
        "present_rate_hz": (len(intervals) * 1e9 / sum(intervals)
                            if intervals and len(intervals) == frames - 1 else None),
        "fps_acceptance": None,
        "note": "CPU wall throughput covers timed work only. It cannot certify displayed or "
                "rendered FPS. A sample value of -1 indicates unavailable timing.",
    }


def valid_span(event, earliest):
    return (isinstance(event["start"], int) and isinstance(event["end"], int)
            and earliest <= event["start"] < event["end"])


def vulkan_submits(db, tid, frames):
    """Two initialization presents, one synchronous submit per preview, then drain."""
    cycle = ["vkAcquireNextImageKHR", "vkQueueSubmit", "vkQueuePresentKHR", "vkWaitSemaphores"]
    api = db.execute("""
        SELECT a.*, s.value AS name FROM VULKAN_API a LEFT JOIN StringIds s ON s.id=a.nameId
        WHERE s.value IS NULL OR s.value GLOB 'vkAcquireNextImage*' OR s.value GLOB 'vkQueueSubmit*'
           OR s.value GLOB 'vkQueuePresent*' OR s.value GLOB 'vkWaitSemaphores*' ORDER BY a.start
    """).fetchall()
    starts, submits, previous = [], {}, -1
    for i, call in enumerate(api):
        if call["name"] not in cycle or call["globalTid"] != tid or not valid_span(call, previous):
            raise ValueError("unexpected Vulkan API, thread or call order")
        previous = call["end"]
        if call["name"] == cycle[0]:
            starts.append(i)
        if call["name"] == cycle[1]:
            cid = call["correlationId"]
            if not isinstance(cid, int) or cid <= 0 or cid in submits or cid != call["endCorrelationId"]:
                raise ValueError("ambiguous Vulkan submit correlation")
            submits[cid] = call
    if (len(starts) != INIT_PRESENTS + frames + DRAIN or
            sum(a["name"] == cycle[2] for a in api) != len(starts) or
            len(api) - starts[INIT_PRESENTS] != (frames + DRAIN) * len(cycle)):
        raise ValueError("unexpected initialization, preview or drain command count")
    # Upload submits may occur between the initialization probes. From the first
    # preview acquisition onwards there must be exactly one full cycle per frame.
    queue = api[starts[0] + 1]["contextId"]
    device = api[starts[0]]["contextId"]
    for i in starts:
        group = api[i:i + len(cycle)]
        if ([a["name"] for a in group] != cycle or not queue or
                group[1]["contextId"] != queue or group[2]["contextId"] != queue or
                not device or group[0]["contextId"] != device or group[3]["contextId"] != device):
            raise ValueError("incomplete or mixed-queue Vulkan frame")
    return api, starts[INIT_PRESENTS:INIT_PRESENTS + frames], submits


def add_nsys(report, path):
    """Only import one batch interval per submission from this exact --trace run."""
    samples = report["samples"]
    if report["backend"] != 3 or report["mode"] != "profile" or any(
            s["gpu_ns"] != -1 or s["present_ns"] != -1 or s["serial"] != samples[0]["serial"] + i
            for i, s in enumerate(samples)):
        raise ValueError("expected consecutive Vulkan profile frames with unfilled timing fields")
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
        db.row_factory = sqlite3.Row
        meta = db.execute("""SELECT name,value FROM META_DATA_CAPTURE
            WHERE name GLOB 'PROCESS_0:ARGUMENT_*' OR name='VULKAN_OPTIONS:GPU_WORKLOAD_BATCHED'""").fetchall()
        args = [str(report[k]) for k in ("width", "height", "frame_count", "mode")] + ["--trace"]
        expected = {f"PROCESS_0:ARGUMENT_{i}": arg for i, arg in enumerate(args)}
        expected["VULKAN_OPTIONS:GPU_WORKLOAD_BATCHED"] = "true"
        if len(meta) != len(expected) or dict(meta) != expected:
            raise ValueError("expected matching --trace arguments and --vulkan-gpu-workload=batch")
        [(pid, local_pid, stdout)] = db.execute("""
            SELECT p.globalPid,p.pid,c.value FROM ProcessStreams t JOIN PROCESSES p USING(globalPid)
            JOIN StringIds f ON f.id=t.filenameId JOIN StringIds c ON c.id=t.contentId
            WHERE f.value GLOB '*_stdout.log'
        """)
        if not isinstance(stdout, str) or not isinstance(pid, int) or not isinstance(local_pid, int):
            raise ValueError("missing process identity or stdout")
        embedded = parse(stdout.splitlines(), width=report["width"], height=report["height"],
                         frames=len(samples), backend=3, mode="profile", trace=True)
        if embedded["samples"] != samples:
            raise ValueError("capture stdout differs from log")
        [gpu] = db.execute("SELECT id,name,uuid FROM TARGET_INFO_GPU")
        if gpu["id"] is None or not gpu["name"] or not gpu["uuid"]:
            raise ValueError("missing Vulkan GPU identity")
        # In a Linux Nsight export, CPU calls include the main thread ID,
        # whereas GPU batches identify their submitting process.
        api, starts, submits = vulkan_submits(db, pid + local_pid, len(samples))
        batches = {}
        for w in db.execute("""
            SELECT w.*,s.value AS name,e.name AS kind FROM VULKAN_WORKLOAD w
            LEFT JOIN StringIds s ON s.id=w.nameId LEFT JOIN ENUM_NSYS_EVENT_CLASS e ON e.id=w.eventClass
        """):
            cid = w["correlationId"]
            if (w["kind"] != "TRACE_PROCESS_EVENT_VULKAN_BATCH_WORKLOAD" or w["name"] != "vkQueueSubmit" or
                    cid != w["endCorrelationId"] or cid not in submits or cid in batches or
                    w["gpu"] != gpu["id"] or w["globalTid"] != pid or
                    w["contextId"] != submits[cid]["contextId"] or
                    not valid_span(w, submits[cid]["start"])):
                raise ValueError("ambiguous or unmatched Vulkan GPU batch")
            batches[cid] = w
    for sample, i in zip(samples, starts):
        cid = api[i + 1]["correlationId"]
        wait_end = api[i + 3]["end"]
        # CPU times use microsecond ticks. Allow one tick of rounding.
        if (cid not in batches or batches[cid]["end"] > wait_end or
                wait_end - api[i]["start"] > sample["elapsed_ns"] + 1000):
            raise ValueError(f"missing or inconsistent GPU batch for frame {sample['index']}")
        sample["gpu_ns"] = batches[cid]["end"] - batches[cid]["start"]
        sample["submit_correlation_id"] = cid
    report["gpu_ns"] = summary(s["gpu_ns"] for s in samples)
    report["gpu_source"] = {
        "method": "Nsight Systems VULKAN_WORKLOAD batch", "file": path.name, "device": dict(gpu),
        "queue_context_id": api[starts[0] + 1]["contextId"], "process_id": local_pid,
        "init_presents": INIT_PRESENTS, "drain_frames": DRAIN,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", required=True, help="stdout log file or - for stdin")
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--nsys-sqlite", type=Path, help="matching Vulkan --trace batch export")
    for name in ("width", "height", "frames", "backend"):
        parser.add_argument("--" + name, required=True, type=int)
    parser.add_argument("--mode", required=True, choices=("profile", "check"))
    args = vars(parser.parse_args())
    log, out = args.pop("log"), args.pop("out")
    trace = args.pop("nsys_sqlite")
    args["trace"] = trace is not None
    try:
        if log == "-":
            report = parse(sys.stdin, **args)
        else:
            if Path(log).resolve() == out.resolve():
                parser.error("output would overwrite the log")
            with open(log, encoding="utf-8") as source:
                report = parse(source, **args)
        if trace:
            if trace.resolve() == out.resolve():
                parser.error("output would overwrite the trace")
            add_nsys(report, trace)
        out.write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    except (OSError, ValueError, OverflowError, sqlite3.Error) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
