"""Rejection tests for the M0 runner. No GPU or external executables needed."""
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

if __package__:
    from . import m0_capture as runner
else:
    import m0_capture as runner


class Capture(unittest.TestCase):
    def test_shader_mismatch(self):
        # Stand in for a compiler so this also runs on non-Vulkan CI hosts.
        def compile_shader(tool, *args):
            if tool == "glslangValidator":
                args[-2].write_bytes(args[-1].read_bytes())
            else:
                self.assertEqual(tool, "spirv-val")

        with tempfile.TemporaryDirectory() as work, patch.object(runner, "output", compile_shader):
            root = Path(work)
            (root / "vulkan").mkdir()
            binary = root / "client"
            for name in runner.SHADERS:
                (root / name).write_bytes(b"SPV:" + name.encode())
            binary.write_bytes(b"\0".join((root / key).read_bytes() for key in runner.SHADERS))
            self.assertEqual(set(runner.check_spirv(binary, root)), set(runner.SHADERS))
            for name in ("vulkan/mesh.frag", "interleave.comp"):
                with self.subTest(shader=name):
                    source = root / name
                    good = source.read_bytes()
                    source.write_bytes(good[:-1] + b"!")
                    with self.assertRaisesRegex(ValueError, "missing or mismatched"):
                        runner.check_spirv(binary, root)
                    source.write_bytes(good)

    def test_modes_cannot_mix(self):
        with patch.dict("os.environ", {"VK_INSTANCE_LAYERS": "VK_LAYER_KHRONOS_validation"}):
            with self.assertRaisesRegex(ValueError, "disable explicit"):
                runner.capture(3840, 2160, 3, 3, "profile", False, False)
        with self.assertRaisesRegex(ValueError, "Vulkan profile"):
            runner.capture(3840, 2160, 3, 3, "check", True, False)
        with self.assertRaisesRegex(ValueError, "color replay"):
            runner.capture(3840, 2160, 3, 1, "check", False, True)


if __name__ == "__main__":
    unittest.main()
