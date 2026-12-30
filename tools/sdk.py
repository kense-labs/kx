"""Export a standalone, source-only KX SDK. Keep game packages outside it."""
import argparse
import json
import shutil
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LAYERS = {"domain", "application", "interfaces", "infrastructure", "presentation", "tests"}
PACKAGE = {"k.kcl", "k.lock", "kx.k"}
FIXTURES = {"tests/assets/inspection_arm.gltf", "tests/assets/two_materials.gltf"}


def check_game_sources(games):
    """Keep Make's games/*/*/*.k import check exhaustive."""
    for path in games.rglob("*"):
        name = path.relative_to(games)
        if len(name.parts) > 1 and name.parts[1] in (".k-state", "build"):
            continue
        if path.is_symlink() or (path.suffix == ".k" and (
                len(name.parts) != 3 or any(part.startswith(".") for part in name.parts))):
            raise ValueError(f"untracked game source or link: {name}")


def sdk_files(engine):
    """Only audited K sources and self-contained test resources may ship."""
    if engine.is_symlink() or not engine.is_dir():
        raise ValueError(f"invalid engine root: {engine}")
    files = []
    for path in sorted(engine.rglob("*")):
        name = path.relative_to(engine)
        if name.parts[0] in (".k-state", "build"):
            continue
        if path.is_symlink():
            raise ValueError(f"SDK link: {name}")
        if path.is_dir():
            continue
        if name.as_posix() in FIXTURES:
            asset = json.loads(path.read_bytes())
            for key in ("images", "buffers"):
                for entry in asset.get(key, []):
                    if "uri" in entry and not entry["uri"].startswith("data:"):
                        raise ValueError(f"external SDK resource in {name}")
        elif name.as_posix() not in PACKAGE and not (
            len(name.parts) == 2 and name.parts[0] in LAYERS and name.suffix == ".k"
        ):
            raise ValueError(f"unlisted SDK entry: {name}")
        files.append(name)
    missing = (PACKAGE | FIXTURES) - {p.as_posix() for p in files}
    if missing:
        raise ValueError(f"missing SDK files: {sorted(missing)}")
    return files


def export(root, dest):
    files = sdk_files(root / "engine")
    dest.mkdir(parents=True, exist_ok=False)
    for name in files:
        target = dest / "engine" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / "engine" / name, target)
    shutil.copyfile(root / "LICENSE", dest / "LICENSE")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, help="new directory, omit to audit only")
    args = parser.parse_args()
    try:
        if args.out:
            export(ROOT, args.out)
        else:
            sdk_files(ROOT / "engine")
            check_game_sources(ROOT / "games")
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    print("ok KX SDK file and resource boundaries")


if __name__ == "__main__":
    main()
