"""Small deterministic tests for capture framing, decoding and error maps."""
import struct
import tempfile
import unittest
from pathlib import Path

import compare_box_views as views


class BoxViewTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name)
        self.output = self.path / "diff.png"

    def test_layout_and_header(self):
        for ver, count, total in ((1, 42, 14966784), (2, 50, 18653184), (3, 126, 53673984), (4, 162, 54411264)):
            planes = list(views.layout(ver))
            self.assertEqual(len(planes), count)
            size = sum(w*h*struct.calcsize("<"+views.FORMATS[k][0]) for _, k, _, w, h in planes)
            self.assertEqual(size, total)
        self.assertEqual([i for i, k, *_ in views.layout(3) if k == "direct"], list(range(12)))
        for raw in (b"", b"KXVIEW2X", b"KXVIEW2M" + bytes(4), b"KXVIEW3M", b"KXVIEW3X", b"KXVIEW4D", b"KXVIEW5M"):
            f = self.path / "test.bin"
            f.write_bytes(raw)
            with self.assertRaises(ValueError):
                views.capture(f)

    def test_refuse_incompatible_inputs(self):
        f = self.path / "left"
        g = self.path / "right"
        with f.open("wb") as out:
            out.write(b"KXVIEW2M")
            out.truncate(18653192)
        with self.assertRaises(ValueError):
            views.compare(f, f, self.path / "out")
        with g.open("wb") as out:
            out.write(b"KXVIEW1D")
            out.truncate(14966792)
        with self.assertRaises(ValueError):
            views.compare(f, g, self.path / "out")
        with f.open("ab") as out:
            out.write(b"!")
        with self.assertRaises(ValueError):
            views.capture(f)

    def test_exact_and_one_channel_change(self):
        a = bytes([1, 2, 3, 255, 5, 6, 7, 255])
        result = views.measure("screen", 2, 1, a, a, self.output)
        self.assertTrue(result["identical_bytes"])
        b = a[:5] + bytes([12]) + a[6:]
        result = views.measure("screen", 2, 1, a, b, self.output)
        self.assertFalse(result["identical_bytes"])
        self.assertEqual(result["different"], 1)
        self.assertEqual(result["mae"], 1)
        self.assertEqual(result["maximum_at"], dict(x=1, y=0, channel=1, left=6, right=12))
        self.assertTrue(self.output.read_bytes().startswith(b"\x89PNG"))

    def test_ao_and_signed_zero(self):
        a = struct.pack("<8e", 0, 0, 0, 1, 0, 0, 0, 1)
        b = struct.pack("<8e", -0.0, 0, 0, 1, 0, 0, 0, 1 - 2**-11)
        result = views.measure("velocity_extra", 2, 1, a, b, self.output)
        self.assertEqual(result["different_by_channel"], [0, 0, 0, 1])
        self.assertEqual(result["maximum"], 2**-11)
        self.assertEqual(result["different"], 1)
        self.assertEqual(result["storage_only"], 1)
        self.assertFalse(result["identical_bytes"])
        result = views.measure("velocity_extra", 1, 1, a[:8], b[:8], self.output)
        self.assertEqual(result["different"], 0)
        self.assertEqual(result["storage_only"], 1)
        self.assertFalse(result["identical_bytes"])
        with self.assertRaises(ValueError):
            views.measure("velocity_extra", 2, 1, a, b[:8], self.output)

    def test_same_coordinate_counts(self):
        # Offsets refer to the same frame in two captures. A signed-zero change
        # counts as different HDR storage even when the numeric value is equal.
        a = b"prefix" + bytes([1, 2, 3, 255]) * 3 + struct.pack("<4e", 0, 0, 0, 1) * 3
        b = bytearray(a)
        b[6] += 1
        b[10] += 1
        b[26:34] = struct.pack("<4e", -0.0, 0, 0, 1)
        self.assertEqual(views.screen_overlap(a, b, 6, 18, 3),
                         dict(identical_hdr=2, different_screen_with_identical_hdr=1))

    def test_ground_face_and_color_variation(self):
        ground = struct.pack("<4e", 0.239990234375, 0.2099609375, 0.159912109375, 1) * 2
        other = struct.pack("<4e", 0.24, 0.22, 0.16, 1) * 2
        for frame in (7, 10):
            views.measure("probe", 2, 1, ground, ground, self.output, frame=frame, face=3)
            with self.assertRaises(ValueError):
                views.measure("probe", 2, 1, ground, other, self.output, frame=frame, face=3)
        for frame, face in ((0, 3), (7, 2)):
            with self.assertRaises(ValueError):
                views.measure("probe", 2, 1, ground, ground, self.output, frame=frame, face=face)
        color = ground[:8] + other[8:]
        views.measure("probe", 2, 1, color, color, self.output)

    def test_convolution_pairs(self):
        pairs = [(frame, k, face, size) for frame, k, face, size, _ in views.layout(4)
                 if k in ("probe_mip2", "irradiance")]
        self.assertEqual(pairs, [(f, k, face, w) for f in (0, 7, 10) for face in range(6)
                                 for k, w in (("probe_mip2", 64), ("irradiance", 32))])
        for k in ("probe_mip2", "irradiance"):
            invalid = struct.pack("<4e", 0, 1, 2, 0)
            with self.assertRaises(ValueError):
                views.measure(k, 1, 1, invalid, invalid, self.output)

    def test_same_pixel_in_history_planes(self):
        left = b"prefix" + struct.pack("<4e", 1, 0.5, 2, 1) * 6
        right = left[:-8] + struct.pack("<4e", 1.5, 0.5, 1.75, 1)
        for kind in views.HISTORY + views.MRT:
            hit = views.samples_at(left, right, 6, kind, 2, 1, 3)
            self.assertEqual(hit["absolute"], (0.5, 0, 0.25, 0))
            self.assertEqual(views.samples_at(left, right, 6, kind, 1, 1, 3)["absolute"], (0,)*4)
            with self.assertRaises(ValueError):
                bad = struct.pack("<4e", float("nan"), 0.5, 1.75, 1)
                views.measure(kind, 1, 1, bad, right[-8:], self.output)

    def test_invalid_depth_alpha_and_empty_images(self):
        for value in (float("nan"), float("inf"), -0.01, 1.01, 0.25):
            data = struct.pack("<2f", 0.25, value)
            with self.assertRaises(ValueError):
                views.measure("depth", 2, 1, data, data, self.output)
        for kind, fmt in (("screen", "4B"), ("probe", "4e")):
            data = struct.pack("<" + fmt, 1, 2, 3, 0)
            with self.assertRaises(ValueError):
                views.measure(kind, 1, 1, data, data, self.output)


if __name__ == "__main__":
    unittest.main()
