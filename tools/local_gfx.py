"""Run with a temporary path lock, preserving the release manifest and package cache.

Use python3 tools/local_gfx.py make check or python3 tools/local_gfx.py --scene.
The scene gate requires a real Metal, D3D12 or Vulkan frame and recovery.
"""
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

root = pathlib.Path(__file__).resolve().parents[1]
gfx = root.parent / 'k-gfx'
pin = 'git = "kense-labs/k-gfx" ref = "main"'
manifest = (root / 'k.kcl').read_text()
if manifest.count(pin) != 1 or not (gfx / 'k.kcl').exists():
    sys.exit("Expected KX manifest and sibling k-gfx checkout")
subprocess.run(['k', 'audit'], cwd=root, check=True)
# Resolve the same workspace tools as the normal Makefile even in a temporary project.
for name, relative in [('KRUN', 'krun/build/krun'), ('KRUN_KNIX_BIN', 'knix/build/knix')]:
    tool = root.parent / relative
    if tool.is_file():
        os.environ.setdefault(name, str(tool))
cache = gfx / 'build/native-check/_deps'
if cache.is_dir():
    os.environ.setdefault('K_GFX_FETCHCONTENT_CACHE', str(cache))
with tempfile.TemporaryDirectory(prefix='kx-local-') as tmp:
    project = pathlib.Path(tmp) / "kx"
    if os.name != "nt":
        (project.parent / "k-gfx").symlink_to(gfx, target_is_directory=True)
    # K resolves source symlinks before searching for the nearest manifest.
    shutil.copytree(root, project, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns('.git', 'build', 'vendor', '__pycache__', '.bmc', '.k-state', 'feedback'))
    (project / 'k.kcl').write_text(manifest.replace(pin, f'path = "{gfx.as_posix()}"'))
    subprocess.run(['k', 'lock', '--offline'], cwd=project, check=True)
    subprocess.run(['k', 'audit'], cwd=project, check=True)
    print(next(row for row in (project / 'k.lock').read_text().splitlines()
               if row.startswith('path\tgfx\t')), flush=True)
    if sys.argv[1:] == ['--scene']:
        sys.exit(subprocess.run([sys.executable, 'tools/native_scene_e2e.py'], cwd=project).returncode)
    else:
        sys.exit(subprocess.run(sys.argv[1:] or ['make', 'check'], cwd=project).returncode)
