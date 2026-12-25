"""Hold requirements.yml to galaxy.yml, as the gate asks every caller to.

The stand-in collection depends on nothing, so what this can check is that both
files say so together. A caller's own script checks its pins and bounds.
"""
import argparse
import pathlib
import sys

import yaml

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--resolve-git", action="store_true", help="accepted, as every caller's script takes it; there is no git source here")
parser.parse_args()
root = pathlib.Path(__file__).resolve().parent.parent
needed = set(yaml.safe_load((root / "galaxy.yml").read_text())["dependencies"])
pinned = {entry["name"] for entry in yaml.safe_load((root / "requirements.yml").read_text())["collections"]}
if needed != pinned:
    sys.exit(f"galaxy.yml needs {sorted(needed)} and requirements.yml pins {sorted(pinned)}")
print("pins: ok")
