"""Raise each pin of requirements.yml to the highest release inside its bound in galaxy.yml.

A release is a tag X.Y.Z or vX.Y.Z of the repository, and the pin is its commit, with the release as a comment. The bound alone
holds a version back, and the lint gate judges what this wrote.
"""
import argparse
import pathlib
import re
import subprocess

import yaml
from packaging.specifiers import SpecifierSet
from packaging.version import Version

TAG = re.compile(r"refs/tags/(v?\d+\.\d+\.\d+)(\^\{\})?")


def tags(repository):
    """Return the commit of each release of a repository. An annotated tag is listed twice, and its commit comes second."""
    listed = subprocess.run(["git", "ls-remote", "--tags", repository], check=True, capture_output=True, text=True).stdout
    rows = [line.split("\t") for line in listed.splitlines()]
    return {found.group(1): commit for commit, found in ((commit, TAG.fullmatch(name)) for commit, name in rows) if found}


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
        name, pinned = entry["name"], str(entry.get("version"))
        asked = needed.get(name.rsplit("/", 1)[-1].removesuffix(".git"))
        if asked is None or entry.get("type") == "dir":
            continue
        releases = tags(name.removeprefix("git+"))
        newest = highest(releases, asked)
        if newest and releases[newest] != pinned:
            line = rf"({re.escape(name)}\n(?:.*\n)*?\s+version: )[\"']?{re.escape(pinned)}[\"']?.*"
            text = re.sub(line, rf"\g<1>{releases[newest]} # {newest}", text, count=1)
            print(f"{name}: {newest}, {releases[newest]}")
    file.write_text(text, encoding="utf-8")


if __name__ == "__main__":
    main()
