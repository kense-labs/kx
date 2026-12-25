"""Free motion of an impulsively driven sphere, including substeps and reset."""

import json
import math
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

KX = Path(sys.argv[1] if len(sys.argv) > 1 else "build/kx").resolve()


def run(path, substeps, body=None, base=None, invalid=False, **options):
    scene = dict(
        name="damping",
        version=1,
        gravity=0,
        substeps=substeps,
        eye=[2, 1, 2],
        look=[0, 0, 0],
        bodies=[
            dict(id="base", half=[0.2] * 3, pos=[0, -1, 0], **(base or {})),
            dict(
                id="ball",
                radius=0.1,
                pos=[0, 0.3, 0],
                dynamic=True,
                density=250,
                **(body or {}),
            ),
        ],
        drives=[],
        impulses=[dict(tick=0, link="ball", impulse=[1, 0, 0], point=[0, 0.015, 0])],
    )
    scene.update(options)
    path.write_text(json.dumps(scene))
    command = '{"op":"step","ticks":60}\n'
    proc = subprocess.run(
        [KX, "robot", "run", path],
        capture_output=True,
        text=True,
        timeout=10,
        input=command + '{"op":"reset"}\n' + command,
    )
    rows = list(map(json.loads, proc.stdout.splitlines()))
    if invalid:
        assert (
            proc.returncode == 2
            and len(rows) == 1
            and rows[0]["error"] == ("bad_environment" if options else "bad_body")
        ), proc
        return
    assert proc.returncode == 0 and len(rows) == 4 and rows[:2] == rows[2:], proc
    assert rows[1]["impulses_applied"] == 1 and rows[1]["tick"] == 60
    return rows[1]["bodies"]["ball"]


def verify(path):
    # The numerical tolerance scale must not rescale positions, time,
    # gravity, material properties or impulses in the public interface.
    default = run(path, 4)
    for scale in (0.2, 0.25, 0.5, 1):
        assert run(path, 4, tolerance_scale=scale) == default
    for scale in (0, 0.199, 1.001, False, None, "1"):
        run(path, 4, invalid=True, tolerance_scale=scale)
    for substeps in (1, 4, 12):
        assert run(path, substeps) == run(
            path, substeps, dict(linear_damping=0, angular_damping=0.08)
        )
        for linear, angular in ((2, 3), (0, 0), (0, 2), (3, 0), (120, 120)):
            ball = run(
                path, substeps, dict(linear_damping=linear, angular_damping=angular)
            )

            def decay(d):
                return (1 + d / (120 * substeps)) ** (-60 * substeps)

            mass = 250 * 4 * math.pi * 0.1**3 / 3
            inertia = 0.4 * mass * 0.1**2
            assert math.isclose(
                ball["v"][0], decay(linear) / mass, rel_tol=1e-4, abs_tol=1e-6
            ), ball
            assert math.isclose(
                ball["omega"][2],
                -0.015 * decay(angular) / inertia,
                rel_tol=1e-4,
                abs_tol=1e-6,
            ), ball
    for name in ("linear_damping", "angular_damping"):
        for value in (-0.01, 120.1, "1", True, None):
            run(path, 4, {name: value}, invalid=True)
        run(path, 4, base={name: 1}, invalid=True)


if __name__ == "__main__":
    with TemporaryDirectory() as folder:
        verify(Path(folder) / "sphere.json")
    print("damping: translation, rotation, substeps, reset and invalid bodies passed")
