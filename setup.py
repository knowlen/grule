#!/usr/bin/env python3
"""Install or uninstall the Grule World of Warcraft addon.

Standard library only; nothing is installed into Python. Usage:

    python3 setup.py                 # same as --install
    python3 setup.py --install
    python3 setup.py --uninstall     # removes the addon folders, keeps saved settings
    python3 setup.py --uninstall --purge   # also deletes its saved settings (game must be closed)

Options: --wow-dir PATH (or env WOW_DIR) for another machine, --flavor for another
game version folder, --dry-run to print what would happen.
"""
import argparse
import os
import re
import shutil
import sys
import time
from pathlib import Path

ADDON = "Grule"                     # main folder; its .toc version is reported
# Grule_BugReports holds no logic: it exists so problem reports are saved to a file of that
# name (the game names a saved file after the addon folder that declares it).
ADDONS = ["Grule", "Grule_BugReports"]
SAVED_FILES = ["Grule.lua", "Grule_BugReports.lua"]
# Default: a "World of Warcraft" folder two levels above this file; else pass --wow-dir or WOW_DIR.
DEFAULT_WOW_DIR = str(Path(__file__).resolve().parents[2] / "World of Warcraft")
DEFAULT_FLAVOR = "_forever_"
UNINSTALL_NOTE = ""

HERE = Path(__file__).resolve().parent


def packaged(folder):
    """Top-level names of `folder` that belong in the addon: everything except dot files and
    what .pkgmeta leaves out (its `ignore:` list and the folders `move-folders:` lifts out)."""
    skip, section = {"__pycache__"}, None
    meta = folder / ".pkgmeta"
    if meta.is_file():
        for line in meta.read_text(encoding="utf-8").splitlines():
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            if not line[0].isspace():
                section = line.split(":", 1)[0].strip()
            elif section == "ignore":
                skip.add(line.strip().lstrip("-").strip().split("/")[0])
            elif section == "move-folders":
                skip.add(line.split(":", 1)[0].strip().split("/", 1)[1].split("/")[0])
    return sorted(p for p in folder.iterdir() if not p.name.startswith(".") and p.name not in skip)


def source(name):
    """The repository root is the main addon's folder; every other addon is a folder inside it."""
    return HERE if name == ADDON else HERE / name


def copy_addon(name, stage):
    if name != ADDON:
        shutil.copytree(source(name), stage)
        return
    stage.mkdir()
    for p in packaged(HERE):
        (shutil.copytree if p.is_dir() else shutil.copy2)(p, stage / p.name)


def fail(msg):
    print("error: " + msg, file=sys.stderr)
    sys.exit(1)


def game_running():
    """True if a Wow*.exe process is running on this machine (Linux /proc; Wine/Proton included)."""
    proc = Path("/proc")
    if not proc.is_dir():
        return False
    for p in proc.iterdir():
        if not p.name.isdigit():
            continue
        try:
            argv0 = (p / "cmdline").read_bytes().split(b"\0", 1)[0].decode("utf-8", "replace")
        except OSError:
            continue
        if re.fullmatch(r"wow[a-z]*\.exe", re.split(r"[\\/]", argv0)[-1].lower()):
            return True
    return False


def toc_field(folder, name, field):
    toc = folder / (name + ".toc")
    if not toc.is_file():
        return None
    m = re.search(rf"^## {field}:\s*(.+)$", toc.read_text(encoding="utf-8", errors="replace"), re.M)
    return m.group(1).strip() if m else "?"


def addons_dir(args):
    flavor_dir = Path(args.wow_dir).expanduser() / args.flavor
    if not flavor_dir.is_dir():
        fail(f"{flavor_dir} not found; pass --wow-dir (the folder holding {args.flavor}) or --flavor")
    return flavor_dir, flavor_dir / "Interface" / "AddOns"


def dest_for(addons, name):
    dest = addons / name
    if dest.resolve().parent != addons.resolve():
        fail(f"refusing to touch {dest}: not directly inside {addons}")
    return dest


def saved_files(flavor_dir):
    wtf = flavor_dir / "WTF"
    if not wtf.is_dir():
        return []
    names = set(SAVED_FILES) | {n + ".bak" for n in SAVED_FILES}
    return sorted(p for p in wtf.rglob("*.lua*") if p.name in names and p.is_file())


def install(args):
    for name in ADDONS:
        if toc_field(source(name), name, "Interface") is None:
            fail(f"{name}.toc missing from {source(name)}")
    flavor_dir, addons = addons_dir(args)
    print(f"Installing {ADDON} {toc_field(HERE, ADDON, 'Version')} "
          f"(Interface {toc_field(HERE, ADDON, 'Interface')}) into {addons}")
    if args.dry_run:
        for name in ADDONS:
            print(f"  {name}")
        return
    addons.mkdir(parents=True, exist_ok=True)
    stamp = int(time.time())
    staged = []
    try:
        for name in ADDONS:                       # copy everything first, swap only when all copies worked
            stage = addons / f".{name}.installing-{os.getpid()}"
            copy_addon(name, stage)
            staged.append((name, stage))
        for name, stage in staged:
            dest = dest_for(addons, name)
            old = addons / f".{name}.old-{stamp}"
            if dest.exists():
                dest.rename(old)
            stage.rename(dest)
            shutil.rmtree(old, ignore_errors=True)
            print(f"  {name}")
    except BaseException:
        for _, stage in staged:
            shutil.rmtree(stage, ignore_errors=True)
        for name in ADDONS:                       # put back anything moved aside
            old, dest = addons / f".{name}.old-{stamp}", addons / name
            if old.exists() and not dest.exists():
                old.rename(dest)
        raise
    print("Done. In game, type /reload (or log in) to load it. Open it with /gr.")


def uninstall(args):
    flavor_dir, addons = addons_dir(args)
    found = saved_files(flavor_dir)
    if args.purge and found and game_running():
        fail("the game is running; it would rewrite the saved settings on logout. Quit the game, then retry.")
    for name in ADDONS:
        dest = dest_for(addons, name)
        if dest.exists():
            print(f"Removing {dest}")
            if not args.dry_run:
                shutil.rmtree(dest)
    if found:
        if args.purge:
            for p in found:
                print(f"Deleting {p}")
                if not args.dry_run:
                    p.unlink()
        else:
            print("Saved settings kept (a reinstall picks them up). Delete them with --purge:")
            for p in found:
                print(f"  {p}")
    print()
    print(UNINSTALL_NOTE)
    if game_running():
        print("\nThe game is running: type /reload or log out so it stops using the addon.")


def main():
    ap = argparse.ArgumentParser(description=f"Install or uninstall the {ADDON} WoW addon.")
    mode = ap.add_mutually_exclusive_group()
    mode.add_argument("--install", action="store_true", help="copy the addon into the game (default)")
    mode.add_argument("--uninstall", action="store_true", help="remove the addon folders from the game")
    ap.add_argument("--purge", action="store_true", help="with --uninstall: also delete saved settings")
    ap.add_argument("--wow-dir", default=os.environ.get("WOW_DIR", DEFAULT_WOW_DIR),
                    help="the 'World of Warcraft' folder (default: $WOW_DIR or %(default)s)")
    ap.add_argument("--flavor", default=DEFAULT_FLAVOR, help="game version folder (default: %(default)s)")
    ap.add_argument("--dry-run", action="store_true", help="print what would happen, change nothing")
    args = ap.parse_args()
    if args.purge and not args.uninstall:
        ap.error("--purge only works with --uninstall")
    uninstall(args) if args.uninstall else install(args)


if __name__ == "__main__":
    main()
