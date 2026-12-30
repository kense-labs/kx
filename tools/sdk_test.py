"""Exercise SDK boundaries in a fresh directory, without a parent workspace."""
import argparse
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

from sdk import ROOT, export, sdk_files

K = os.environ.get("K", "k")


def run(cwd, *cmd):
    subprocess.run(cmd, check=True, cwd=cwd, timeout=1200)


def reject_import(work, source, target):
    src = work / source
    src.parent.mkdir(parents=True, exist_ok=True)
    src.write_text(f"import {target};\n", encoding="utf-8")
    result = subprocess.run(
        [K, "run", str(ROOT / "tools/architecture.k"), "--", source], cwd=work,
        text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
    if not result.returncode or f"forbidden import: {source} -> {target}" not in result.stdout:
        raise RuntimeError(f"expected forbidden import of {target}: {result.stdout}")


def negative_cases(work):
    reject_import(work, "engine/domain/leak.k", "games.flagship.domain.slate")
    reject_import(work, "games/flagship/bin/leak.k", "engine.application.render3d")
    reject_import(work, "games/another/tests/leak.k", "gfx")
    export(ROOT, work / "bad")
    engine = work / "bad/engine"
    asset = engine / "tests/assets/two_materials.gltf"
    doc = json.loads(asset.read_bytes())
    doc["images"] = [{"uri": "../../../games/flagship/assets/stone.png"}]
    asset.write_text(json.dumps(doc), encoding="utf-8")
    try:
        sdk_files(engine)
    except ValueError as exc:
        if "external SDK resource" not in str(exc):
            raise
    else:
        raise RuntimeError("SDK accepted a game resource")


def standalone(work, native, warm):
    sdk = work / "sdk"
    export(ROOT, sdk)
    engine = sdk / "engine"
    exe = ".exe" if os.name == "nt" else ""
    tests = sdk / ("core" + exe)
    run(engine, K, "audit")
    flags = ["--locked"] if warm else ["--locked", "--offline"]
    run(engine, K, "build", *flags, "--stdlib", "..", "-O0", "-o", tests)
    run(sdk, tests)
    # The first client imports only the public package. No game code or assets
    # are present when compiling it. Seed dependency pins from the engine.
    client = sdk / "clients/sample"
    client.mkdir(parents=True)
    (client / "k.kcl").write_text(
        'package { name = "sample" version = "0.1.0" edition = "2026" }\n'
        'dependencies { kx = { path = "../../engine" } }\n'
        'build { entry = "sample.k" output = "build" }\n', encoding="utf-8")
    shutil.copyfile(engine / "k.lock", client / "k.lock")
    shutil.copyfile(ROOT / "tools/sdk_client.k", client / "sample.k")
    run(client, K, "lock", "--offline")
    sample = sdk / ("sample" + exe)
    run(client, K, "build", *flags, "--stdlib", "../..", "-O0", "-o", sample)
    if native:
        run(sdk, sample)
    shutil.rmtree(client)
    # Now restore only the new game package. The original workspace, other
    # games, tools, fixtures and environment-specific K state stay outside.
    isolated = sdk / "games/flagship"
    game = ROOT / "games/flagship"
    shutil.copytree(game, isolated, ignore=shutil.ignore_patterns("build", ".k-state"))
    run(isolated, K, "audit")
    run(isolated, K, "check", "bin/rain.k", *flags, "--stdlib", "../..")
    run(isolated, K, "build", *flags, "--stdlib", "../..", "-O2", "-o", sdk / ("flagship" + exe))
    if native:
        run(sdk, sdk / ("flagship" + exe), "640", "360", "3", "check")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--native", action="store_true", help="also run clients on native hardware")
    parser.add_argument("--warm", action="store_true", help="allow native build dependencies to download")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="kx-sdk-") as directory:
        negative_cases(Path(directory))
        standalone(Path(directory), args.native, args.warm)
    print("ok SDK isolation, independent engine tests and external clients")
