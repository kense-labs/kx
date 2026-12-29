"""Portable unit tests for measurement validation, independent of a live GPU."""
import ctypes
from pathlib import Path
import tempfile
import unittest

import windows_scene_memory as memory


A = "pid_42_luid_0x00000000_0x00013C56_phys_0"
B = "pid_42_luid_0x00000000_0x00013C57_phys_0"
DEDICATED, SHARED = memory.COUNTERS


def sample(time, a, b):
    return {"ns": time, "metrics": {DEDICATED: {A: a, B: b}, SHARED: {A: 0, B: 2}}}


def trace():
    return dict(pid=42, elapsed_ns=100, peak_working_set_bytes=500,
                samples=[sample(1, 5, 7), sample(50, 8, 1), sample(99, 0, 0)])


class SceneMemoryTests(unittest.TestCase):
    def test_sum_per_timestamp(self):
        self.assertEqual(memory.peaks(trace()), {DEDICATED: 12, SHARED: 2})

    def test_invalid_observations(self):
        for field, value in (("pid", 4), ("samples", []), ("elapsed_ns", 98),
                             ("peak_working_set_bytes", 0), ("samples", [sample(1, 0, 0)]),
                             ("samples", [sample(1, 8, 1), sample(1, 2, 0)]),
                             ("samples", [sample(2, 8, 1), sample(1, 2, 0)]),
                             ("samples", [sample(1, -1, 7)]), ("samples", [sample(1, True, 7)])):
            with self.subTest(field=field, value=value), self.assertRaises(ValueError):
                memory.peaks({**trace(), field: value})
        for key in (A, B):
            report = trace()
            del report["samples"][0]["metrics"][SHARED][key]
            with self.assertRaises(ValueError):
                memory.peaks(report)

    def test_pid_is_exact_and_array_can_grow(self):
        names = [A, A.replace("pid_42_", "pid_420_")]
        items = (memory.Item * 2)()
        for i, name in enumerate(names):
            items[i].name = name
            items[i].value.value = 100 + i

        def read(handle, fmt, size, count, buf):
            if buf is None or len(buf) < ctypes.sizeof(items):
                size._obj.value += ctypes.sizeof(memory.Item)
                return memory.PDH_MORE_DATA
            ctypes.memmove(buf, items, ctypes.sizeof(items))
            count._obj.value = len(items)
            return 0

        self.assertEqual(memory.pid_values(read, None, 42), {A: 100})
        items[0].value.status = 2
        with self.assertRaises(ValueError):
            memory.pid_values(read, None, 42)

    def test_failed_measurement_does_not_publish_or_overwrite(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "report.json"
            source = Path(__file__)
            invalid = trace()
            invalid["samples"].clear()
            with self.assertRaises(ValueError):
                memory.save_report(path, invalid, source, source)
            self.assertFalse(path.exists())
            path.write_text("original")
            with self.assertRaises(FileExistsError):
                memory.save_report(path, trace(), source, source)
            self.assertEqual(path.read_text(), "original")


if __name__ == "__main__":
    unittest.main()
