"""Material framing, validity and strict byte-comparison checks."""
from io import BytesIO
import unittest
from unittest.mock import patch

import compare_materials as materials


class Materials(unittest.TestCase):
    def test_layout(self):
        entries = list(materials.layout())
        self.assertEqual(len(entries), 264)
        self.assertEqual(len(set(entries)), 264)
        self.assertEqual(sum(w*w*4 for _, _, w in entries), 134217696)
        self.assertEqual(entries[:2], [(0, 0, 1024), (0, 1, 512)])
        self.assertEqual(entries[-1], (23, 10, 1))

    @staticmethod
    def capture(tag=b"M", tail=bytes((20, 22, 169, 255))):
        return BytesIO(b"KXMATS1" + tag + bytes((16, 18, 165, 255, 20, 22, 169, 255, 20, 22, 169, 255, 24, 26, 173, 255)) + tail)

    @patch.object(materials, "layout", return_value=[(1, 0, 2), (1, 1, 1)])
    def test_last_mip(self, _):
        same = materials.compare(self.capture(), self.capture(b"D"))
        self.assertEqual(same["different_pixels"], 0)
        self.assertTrue(materials.matches(same))
        wrong = bytes((20, 23, 169, 255))
        equal_bad = materials.compare(self.capture(b"M", wrong), self.capture(b"D", wrong))
        self.assertEqual(equal_bad["different_pixels"], 0)
        self.assertEqual(equal_bad["mip_mismatch_channels"], [1, 1])
        self.assertFalse(materials.matches(equal_bad))
        data = materials.compare(self.capture(), self.capture(b"D", bytes((19, 25, 169, 255))))
        self.assertEqual(data["mip_mismatch_channels"], [0, 2])
        self.assertFalse(materials.matches(data))
        self.assertEqual(data["pixels"], 5)
        self.assertEqual(data["different_pixels"], 1)
        self.assertEqual(data["maximum"], 3)
        self.assertEqual(data["planes"][-1]["different_channels"], 2)
        self.assertEqual(data["planes"][-1]["absolute_sum"], 4)

    @patch.object(materials, "layout", return_value=[(1, 0, 2), (1, 1, 1)])
    def test_rejections(self, _):
        good = self.capture(b"D").getvalue()
        for data in (self.capture().getvalue(), b"KXMATS0" + good[7:], self.capture(b"X").getvalue(),
                     good[:-1], good + b"x", good[:8] + bytes(16) + good[-4:],
                     good[:-1] + b"\xfe", good[:-2] + b"\x7f\xff"):
            with self.subTest(data=data), self.assertRaises(ValueError):
                materials.compare(self.capture(), BytesIO(data))

    def test_pixel_positions_and_ties(self):
        # Each column is a different RGBA sum. Adjacent rows have different means.
        parent = b"".join(bytes([i] * 4 + [i+1] * 4 + [i+1] * 4 + [i+2] * 4)
                          for i in (0, 0, 8, 8))
        child = bytes([0]*4 + [2]*4 + [8]*4 + [10]*4)
        self.assertEqual(materials.mip_errors(parent, child, 2), 0)
        self.assertEqual(materials.mip_errors(parent, child[::-1], 2), 16)

    def test_byte_order_and_alpha(self):
        a = bytes((1, 2, 3, 255, 1, 2, 3, 255))
        b = bytes((3, 2, 1, 255, 1, 2, 3, 254))
        self.assertEqual(materials.measure(a, b), dict(different_pixels=2, different_channels=3,
                                                      maximum=2, absolute_sum=5))


if __name__ == "__main__":
    unittest.main()
