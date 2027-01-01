"""Exercise capture rejection paths without a window or GPU."""

import unittest
from unittest.mock import patch

if __package__:
    from . import measure_rain as rain
else:
    import measure_rain as rain

LOG = """kx_wet_begin driver=vulkan width=480 height=270 triangles=12 lights=4
kx_wet_frame index=0 elapsed_us=39000
kx_wet_frame index=1 elapsed_us=6000
kx_wet_frame index=2 elapsed_us=7200
kx_wet_end frames=3
"""


class CaptureTests(unittest.TestCase):
    def parse(self, log):
        return rain.parse(log, 480, 270, 3, dict(triangles=12, lights=4))

    def test_includes_cold_frame(self):
        driver, times = self.parse(LOG)
        self.assertEqual(driver, "vulkan")
        self.assertEqual(
            rain.summarize(times),
            dict(count=3, first_us=39000, max_us=39000, p50_us=7200, p95_us=39000, p99_us=39000),
        )
        self.assertEqual(
            rain.budget_summary(times, 8333),
            dict(budget_us=8333, over_budget_frames=1, p99_within_budget=False),
        )

    @patch("platform.system", return_value="Linux")
    def test_reject_mismatch(self, _):
        for old, new in (
            ("lights=4", "lights=1"),
            ("triangles=12", "triangles=9"),
            ("width=480", "width=240"),
            ("vulkan", "metal"),
            ("index=1", "index=0"),
            ("index=0", "index=3"),
            ("elapsed_us=6000", "elapsed_us=0"),
            ("frames=3", "frames=2"),
        ):
            with self.subTest(field=old), self.assertRaises(ValueError):
                self.parse(LOG.replace(old, new))

    def test_reject_faults_and_splices(self):
        for log in (
            LOG + LOG,
            LOG.split("kx_wet_end")[0],
            "VUID-1\n" + LOG,
            LOG + "SYNC-HAZARD\n",
            LOG + "Validation Error\n",
        ):
            with self.assertRaises(ValueError):
                self.parse(log)

    @patch.dict("os.environ", {"VK_INSTANCE_LAYERS": "VK_LAYER_KHRONOS_validation"})
    def test_validation_never_used_for_profile(self):
        with self.assertRaisesRegex(ValueError, "explicit layers"):
            rain.measure("profile", 3840, 2160, 240)


if __name__ == "__main__":
    unittest.main()
