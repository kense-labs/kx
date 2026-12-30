"""M0 capture framing, timing semantics and CLI tests."""

import json
import sqlite3
import subprocess
import sys
import unittest
from contextlib import closing
from pathlib import Path
from tempfile import TemporaryDirectory

if __package__:
    from . import m0_frames as m0
else:
    import m0_frames as m0


LOG = """startup
kx_m0_begin backend=3 width=3840 height=2160 mode=profile
kx_m0_frame index=0 serial=9 width=3840 height=2160 elapsed_ns=9000000 gpu_ns=400 present_ns=0
driver diagnostic
kx_m0_frame index=1 serial=11 width=3840 height=2160 elapsed_ns=1000000 gpu_ns=-1 present_ns=6000000
kx_m0_frame index=2 serial=12 width=3840 height=2160 elapsed_ns=5000000 gpu_ns=800 present_ns=20000000
kx_m0_end frames=3 handles=0
shutdown
"""
SETTINGS = dict(width=3840, height=2160, frames=3, backend=3, mode="profile")


class Frames(unittest.TestCase):
    def test_separate_clocks(self):
        report = m0.parse(LOG.splitlines(), **SETTINGS)
        self.assertEqual(report["backend_name"], "Vulkan")
        self.assertEqual(report["samples"][1]["gpu_ns"], -1)
        self.assertEqual(report["gpu_ns"]["count"], 2)
        self.assertEqual(report["gpu_ns"]["mean"], 600)
        self.assertEqual(report["wall_ns"]["p50"], 5_000_000)
        self.assertAlmostEqual(report["wall_ns"]["mean_minus_target"], 5_000_000 - 1e9 / 120)
        self.assertEqual(report["wall_throughput_frames_per_s"], 200)
        self.assertEqual(report["present_interval_ns"]["max"], 14_000_000)
        self.assertEqual(report["present_rate_hz"], 100)
        self.assertIsNone(report["fps_acceptance"])

    def test_nearest_rank(self):
        result = m0.summary(range(100, 0, -1))
        for key, value in (("p50", 50), ("p95", 95), ("p99", 99), ("max", 100)):
            self.assertEqual(result[key], value)

    def test_missing_timestamps(self):
        missing = LOG.replace("present_ns=6000000", "present_ns=-1")
        report = m0.parse(missing.splitlines(), **SETTINGS)
        self.assertIsNone(report["present_interval_ns"])
        self.assertIsNone(report["present_rate_hz"])
        with self.assertRaises(ValueError):
            m0.parse(missing.replace("present_ns=20000000", "present_ns=0").splitlines(), **SETTINGS)

    def test_invalid_records(self):
        for old, new in [
            ("backend=3", "backend=1"), ("mode=profile", "mode=check"),
            ("index=0", "index=1"), ("index=2", "index=1"), ("serial=9", "serial=0"),
            ("serial=11", "serial=9"), ("serial=11", "serial=8"),
            ("serial=12 width=3840", "serial=12 width=2560"),
            ("height=2160 elapsed_ns", "height=1440 elapsed_ns"),
            ("elapsed_ns=9000000", "elapsed_ns=0"), ("gpu_ns=800", "gpu_ns=-2"),
            ("gpu_ns=400", ""), ("gpu_ns=400", "gpu_ns=4.0"), ("gpu_ns=800", "gpu_ns=1_000"),
            ("present_ns=20000000", "present_ns=6000000"), ("present_ns=0", "present_ns=-2"),
            ("frames=3", "frames=2"), ("handles=0", "handles=1"),
            ("handles=0", "handles=0 handles=0"), ("handles=0", "handles=0 extra=0"),
            ("shutdown", "kx_m0_unknown"), ("startup", "kx_m0_frame"),
        ]:
            with self.subTest(old=old, new=new), self.assertRaises(ValueError):
                m0.parse(LOG.replace(old, new).splitlines(), **SETTINGS)

    def test_framing(self):
        lines = LOG.splitlines()
        for bad in ([], lines[2:], lines[:6], lines * 2, lines + [lines[6]], lines + [lines[2]],
                    [lines[2]] + lines, lines[:5] + lines[6:], lines[:2] + lines[1:]):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                m0.parse(bad, **SETTINGS)
        for invalid in (dict(frames=0), dict(frames=4), dict(width=0), dict(backend=4), dict(mode="bad")):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                m0.parse(lines, **{**SETTINGS, **invalid})

    def test_cli(self):
        with TemporaryDirectory() as directory:
            log, out = Path(directory) / "run.log", Path(directory) / "result.json"
            command = [sys.executable, "-B", m0.__file__, "--out", str(out), "--width", "3840",
                       "--height", "2160", "--frames", "1", "--backend", "1", "--mode", "check"]
            single = ("kx_m0_begin backend=1 width=3840 height=2160 mode=check\n"
                      "kx_m0_frame index=0 serial=9 width=3840 height=2160 "
                      "elapsed_ns=9000000 gpu_ns=-1 present_ns=-1\n"
                      "kx_m0_end frames=1 handles=0\n")
            log.write_text(single, encoding="utf-8")
            for source in (str(log), "-"):
                subprocess.run(command + ["--log", source], input=single, text=True, check=True)
                report = json.loads(out.read_text(encoding="utf-8"))
                self.assertIsNone(report["gpu_ns"])
                self.assertIsNone(report["present_rate_hz"])
                self.assertEqual(report["mode"], "check")
                out.unlink()
            invalid = subprocess.run(command + ["--log", "-"], input=LOG, text=True, capture_output=True)
            self.assertNotEqual(invalid.returncode, 0)
            self.assertFalse(out.exists())


class Nsight(unittest.TestCase):
    log = "KX trace drain=8\n" + "\n".join(
        ["kx_m0_begin backend=3 width=3840 height=2160 mode=profile"] +
        [f"kx_m0_frame index={i} serial={5+i} width=3840 height=2160 "
         "elapsed_ns=9000 gpu_ns=-1 present_ns=-1" for i in range(3)] +
        ["kx_m0_end frames=3 handles=0"])

    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "trace.sqlite"
        db = sqlite3.connect(self.path)
        self.addCleanup(db.close)
        db.executescript("""
            CREATE TABLE StringIds(id,value);
            INSERT INTO StringIds VALUES (1,'vkAcquireNextImageKHR'),(2,'vkQueueSubmit'),
                (3,'vkQueuePresentKHR'),(4,'vkWaitSemaphores'),(5,'pid_10_stdout.log');
            CREATE TABLE TARGET_INFO_GPU(id,name,uuid);
            INSERT INTO TARGET_INFO_GPU VALUES (0,'test','device-uuid');
            CREATE TABLE META_DATA_CAPTURE(name,value);
            INSERT INTO META_DATA_CAPTURE VALUES ('VULKAN_OPTIONS:GPU_WORKLOAD_BATCHED','true'),
                ('PROCESS_0:ARGUMENT_0','3840'),('PROCESS_0:ARGUMENT_1','2160'),
                ('PROCESS_0:ARGUMENT_2','3'),('PROCESS_0:ARGUMENT_3','profile'),('PROCESS_0:ARGUMENT_4','--trace');
            CREATE TABLE ProcessStreams(globalPid,filenameId,contentId);
            INSERT INTO ProcessStreams VALUES (1000,5,6);
            CREATE TABLE PROCESSES(globalPid,pid);
            INSERT INTO PROCESSES VALUES (1000,10);
            CREATE TABLE ENUM_NSYS_EVENT_CLASS(id,name);
            INSERT INTO ENUM_NSYS_EVENT_CLASS VALUES (93,'TRACE_PROCESS_EVENT_VULKAN_BATCH_WORKLOAD');
            CREATE TABLE VULKAN_API(start,end,globalTid,nameId,contextId,correlationId,endCorrelationId);
            CREATE TABLE VULKAN_WORKLOAD(start,end,globalTid,nameId,contextId,correlationId,endCorrelationId,gpu,eventClass);
        """)
        db.execute("INSERT INTO StringIds VALUES (6,?)", (self.log,))
        for i in range(13):  # 2 initialization, 3 measured, 8 drain
            start = i * 1000
            for name, context in enumerate((40, 38, 38, 40), 1):
                t = start + name * 100
                db.execute("INSERT INTO VULKAN_API VALUES (?,?,1010,?,?,?,?)", (t, t+50, name, context, i+10, i+10))
            if i < 6:  # last seven drain batches unavailable
                db.execute("INSERT INTO VULKAN_WORKLOAD VALUES (?,?,1000,2,38,?,?,0,93)",
                           (start+250, start+300+i, i+10, i+10))
        db.commit()
        db.close()

    def test_explicit_bounds(self):
        report = m0.parse(self.log.splitlines(), trace=True, **SETTINGS)
        m0.add_nsys(report, self.path)
        self.assertEqual([s["gpu_ns"] for s in report["samples"]], [52, 53, 54])
        self.assertEqual(report["gpu_source"]["device"]["name"], "test")
        self.assertIsNone(report["present_rate_hz"])
        self.assertIsNone(report["fps_acceptance"])
        for marker in ("", "KX trace drain=7", "KX trace drain=8\nKX trace drain=8"):
            with self.assertRaises(ValueError):
                m0.parse(self.log.replace("KX trace drain=8", marker).splitlines(), trace=True, **SETTINGS)

    def test_reject_conflicts(self):
        for sql in (
            "UPDATE META_DATA_CAPTURE SET value='false' WHERE name LIKE 'VULKAN%'",
            "UPDATE META_DATA_CAPTURE SET value='1280' WHERE name='PROCESS_0:ARGUMENT_0'",
            "UPDATE StringIds SET value=replace(value,'9000','8000') WHERE id=6",
            "UPDATE VULKAN_API SET globalTid=1011 WHERE start=2200",
            "UPDATE VULKAN_API SET contextId=99 WHERE start=3300",
            "DELETE FROM VULKAN_API WHERE start IN (100,200,300,400)",
            "DELETE FROM VULKAN_API WHERE start=12300",
            "INSERT INTO VULKAN_API VALUES (3260,3265,1010,2,38,99,99)",
            "DELETE FROM VULKAN_WORKLOAD WHERE correlationId=14",
            "UPDATE VULKAN_WORKLOAD SET gpu=1 WHERE correlationId=13",
            "UPDATE VULKAN_WORKLOAD SET endCorrelationId=14 WHERE correlationId=12",
            "UPDATE VULKAN_WORKLOAD SET end=4100 WHERE correlationId=13",
            "UPDATE VULKAN_WORKLOAD SET end=NULL WHERE correlationId=13",
            "INSERT INTO VULKAN_WORKLOAD SELECT * FROM VULKAN_WORKLOAD WHERE correlationId=13",
        ):
            with self.subTest(sql=sql):
                copy = self.path.with_name("mutated.sqlite")
                copy.write_bytes(self.path.read_bytes())
                with closing(sqlite3.connect(copy)) as db:
                    db.execute(sql)
                    db.commit()
                with self.assertRaises(ValueError):
                    m0.add_nsys(m0.parse(self.log.splitlines(), trace=True, **SETTINGS), copy)


if __name__ == "__main__":
    unittest.main()
