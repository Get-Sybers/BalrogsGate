"""Raise each pin of requirements.yml to the highest release inside its bound in galaxy.yml.

A release is a tag X.Y.Z or vX.Y.Z of the repository. A pin that is a commit or a folder is left alone. The bound alone holds a version
back, and `make conform` judges what this wrote.
"""
import argparse
import pathlib
import re
import subprocess

import yaml
from packaging.specifiers import SpecifierSet
from packaging.version import Version

RELEASE = re.compile(r"refs/tags/(v?\d+\.\d+\.\d+)")


def tags(repository):
    """Return the releases of a repository."""
    listed = subprocess.run(["git", "ls-remote", "--tags", "--refs", repository], check=True, capture_output=True, text=True).stdout
    return [found.group(1) for found in (RELEASE.fullmatch(line.split("\t")[1]) for line in listed.splitlines()) if found]


def highest(releases, asked):
    """Return the highest release inside a bound, or nothing."""
    return max((tag for tag in releases if Version(tag) in SpecifierSet(asked)), key=Version, default=None)


def main():
    """Write the new pins, and nothing else of the file."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parent.parent, help="folder of the collection")
    root = parser.parse_args().root
    needed = yaml.safe_load((root / "galaxy.yml").read_text(encoding="utf-8")).get("dependencies") or {}
    file = root / "requirements.yml"
    text = file.read_text(encoding="utf-8")
    for entry in yaml.safe_load(text).get("collections") or []:
        name, version = entry["name"], str(entry.get("version"))
        asked = needed.get(name.rsplit("/", 1)[-1].removesuffix(".git"))
        if asked is None or not re.fullmatch(r"v?\d+\.\d+\.\d+", version):
            continue
        newest = highest(tags(name.removeprefix("git+")), asked)
        if newest and Version(newest) > Version(version):
            text = re.sub(rf"({re.escape(name)}\n(?:.*\n)*?\s+version: \"?){re.escape(version)}", rf"\g<1>{newest}", text, count=1)
            print(f"{name}: {version} -> {newest}")
    file.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
