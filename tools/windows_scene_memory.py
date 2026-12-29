"""Sample the WDDM counters owned by one D3D12 scene process."""
import ctypes as c
from ctypes import wintypes as w
import hashlib
import json
import re
import subprocess
import tempfile
import time

COUNTERS = ("Dedicated Usage", "Shared Usage")
PDH_FMT_LARGE = 0x400
PDH_MORE_DATA = 0x800007D2
PDH_NO_DATA = 0x800007D5


class CounterValue(c.Structure):
    _fields_ = [("status", w.DWORD), ("value", c.c_longlong)]


class Item(c.Structure):
    _fields_ = [("name", w.LPWSTR), ("value", CounterValue)]


class ProcessMemoryCounters(c.Structure):
    _fields_ = [("size", w.DWORD), ("faults", w.DWORD), ("peak", c.c_size_t),
                ("working_set", c.c_size_t), ("quota_and_pagefile", c.c_size_t * 6)]


def check(status):
    if status:
        raise OSError(f"PDH failed with status {status:#x}")


def pid_values(read, counter, pid):
    """The instance list can grow between the size query and the read."""
    size, count = w.DWORD(), w.DWORD()
    for _ in range(4):
        buf = c.create_string_buffer(size.value) if size.value else None
        status = read(counter, PDH_FMT_LARGE, c.byref(size), c.byref(count), buf)
        if status == PDH_MORE_DATA:
            continue
        if status == PDH_NO_DATA or (status == 0 and not count.value):
            return {}
        check(status)
        if buf is None or count.value * c.sizeof(Item) > len(buf):
            raise ValueError("invalid PDH array size")
        result = {}
        for item in c.cast(buf, c.POINTER(Item))[:count.value]:
            name = item.name
            if name and name.lower().startswith(f"pid_{pid}_"):
                if name in result or item.value.status not in (0, 1) or item.value.value < 0:
                    raise ValueError("invalid or duplicate process memory counter")
                result[name] = item.value.value
        return result
    raise OSError("unstable WDDM instance inventory")


def sample_scene(command, cwd, env, timeout):
    pdh = c.WinDLL("pdh")
    psapi = c.WinDLL("psapi", use_last_error=True)
    get_memory = psapi.GetProcessMemoryInfo
    get_memory.argtypes = [w.HANDLE, c.POINTER(ProcessMemoryCounters), w.DWORD]
    get_memory.restype = w.BOOL

    def bind(name, *types):
        function = getattr(pdh, "Pdh" + name)
        function.argtypes = types
        function.restype = w.DWORD
        return function

    open_query = bind("OpenQueryW", w.LPCWSTR, c.c_size_t, c.POINTER(w.HANDLE))
    add = bind("AddEnglishCounterW", w.HANDLE, w.LPCWSTR, c.c_size_t, c.POINTER(w.HANDLE))
    collect = bind("CollectQueryData", w.HANDLE)
    read = bind("GetFormattedCounterArrayW", w.HANDLE, w.DWORD, c.POINTER(w.DWORD),
                c.POINTER(w.DWORD), c.c_void_p)
    close = bind("CloseQuery", w.HANDLE)
    query = w.HANDLE()
    check(open_query(None, 0, c.byref(query)))
    try:
        counters = {}
        for kind in COUNTERS:
            handle = w.HANDLE()
            check(add(query, "\\GPU Process Memory(*)\\" + kind, 0, c.byref(handle)))
            counters[kind] = handle
        stats = ProcessMemoryCounters()
        stats.size = c.sizeof(stats)
        samples, missing = [], 0
        start = time.perf_counter_ns()
        # A file avoids filling a pipe while the child is still drawing.
        with tempfile.TemporaryFile() as output, subprocess.Popen(
                command, cwd=cwd, env=env, stdout=output, stderr=subprocess.STDOUT) as scene:
            try:
                while scene.poll() is None:
                    stamp = time.perf_counter_ns() - start
                    if stamp >= timeout * 1_000_000_000:
                        raise subprocess.TimeoutExpired(command, timeout)
                    # Use only the existing Popen handle to this child.
                    if not get_memory(w.HANDLE(int(scene._handle)), c.byref(stats), stats.size):
                        if scene.poll() is not None:
                            break
                        raise c.WinError(c.get_last_error())
                    check(collect(query))
                    values = {k: pid_values(read, h, scene.pid) for k, h in counters.items()}
                    if all(values.values()):
                        samples.append(dict(ns=stamp, metrics=values))
                    else:
                        missing += 1
                    time.sleep(0.01)
            finally:
                if scene.poll() is None:
                    scene.kill()
                scene.wait()
            elapsed = time.perf_counter_ns() - start
            output.seek(0)
            result = subprocess.CompletedProcess(command, scene.returncode, output.read().decode("utf-8", "replace"))
        return result, dict(pid=scene.pid, elapsed_ns=elapsed, samples=samples, missing=missing,
                            peak_working_set_bytes=stats.peak)
    finally:
        check(close(query))


def peaks(report):
    """Sum adapters at each sample before computing each independent peak."""
    pid = report["pid"]
    if type(pid) is not int or pid <= 0 or report["peak_working_set_bytes"] <= 0:
        raise ValueError("missing scene process measurements")
    high = dict.fromkeys(COUNTERS, 0)
    prior = -1
    for sample in report["samples"]:
        stamp, values = sample["ns"], sample["metrics"]
        if type(stamp) is not int or not prior < stamp <= report["elapsed_ns"]:
            raise ValueError("invalid observation clock")
        prior = stamp
        if set(values) != set(COUNTERS) or values[COUNTERS[0]].keys() != values[COUNTERS[1]].keys():
            raise ValueError("unpaired GPU counters")
        for kind, instances in values.items():
            if not instances:
                raise ValueError("missing GPU instance")
            for name, value in instances.items():
                if not re.fullmatch(rf"pid_{pid}_luid_0x[0-9a-f]+_0x[0-9a-f]+_phys_[0-9]+", name, re.I):
                    raise ValueError("wrong process or adapter")
                if type(value) is not int or value < 0:
                    raise ValueError("invalid GPU allocation")
            high[kind] = max(high[kind], sum(instances.values()))
    if not high[COUNTERS[0]]:
        raise ValueError("no positive dedicated GPU allocation observed")
    return high


def save_report(path, report, binary, lock):
    report.update(backend="D3D12", sampled_peak_bytes=peaks(report),
                  binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                  lock_sha256=hashlib.sha256(lock.read_bytes()).hexdigest())
    payload = json.dumps(report, sort_keys=True, indent=2) + "\n"
    with path.open("x", encoding="utf-8") as output:
        output.write(payload)
    print("D3D12 process memory", len(report["samples"]), "samples", report["sampled_peak_bytes"])
