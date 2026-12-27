"""Hold requirements.yml to galaxy.yml, as the gate asks every caller to.

Every dependency has a pin inside its bound, and with --resolve-git its repository has that tag.
"""
import argparse
import pathlib
import subprocess
import sys

import yaml
from packaging.specifiers import SpecifierSet

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--resolve-git", action="store_true", help="ask each repository for its tag")
arguments = parser.parse_args()
root = pathlib.Path(__file__).resolve().parent.parent
needed = yaml.safe_load((root / "galaxy.yml").read_text())["dependencies"]
entries = yaml.safe_load((root / "requirements.yml").read_text())["collections"]
pinned = {entry["name"].rsplit("/", 1)[-1].removesuffix(".git"): entry for entry in entries}
if set(needed) != set(pinned):
    sys.exit(f"galaxy.yml needs {sorted(needed)} and requirements.yml pins {sorted(pinned)}")
for name, entry in pinned.items():
    if entry["version"] not in SpecifierSet(needed[name]):
        sys.exit(f"{name} is pinned to {entry['version']}, and galaxy.yml asks for {needed[name]}")
    if arguments.resolve_git:
        subprocess.run(["git", "ls-remote", "--exit-code", "--tags", entry["name"], f"refs/tags/{entry['version']}"], check=True)
print("pins: ok")
