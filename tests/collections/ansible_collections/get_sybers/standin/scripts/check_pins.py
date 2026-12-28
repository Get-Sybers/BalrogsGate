"""Hold the pins of this collection together.

Every dependency of galaxy.yml has a bound, and its pin in requirements.yml is a full commit with the release that it is as
a comment, inside that bound: a tag can be moved, and a commit cannot. Every role asks for the ansible-core of
meta/runtime.yml, and no role dependency carries a version. With --resolve-git each repository is asked whether its release
is that commit.
"""
import argparse
import pathlib
import re
import subprocess
import sys

import yaml
from packaging.specifiers import InvalidSpecifier, SpecifierSet
from packaging.version import Version

NOTED = re.compile(r"^\s+version:\s*[\"']?([0-9a-f]{40,64})[\"']?[ \t]+#[ \t]*(v?\d+\.\d+\.\d+)[ \t]*$", re.MULTILINE)


def load(path):
    """Return what a YAML file holds."""
    return yaml.safe_load(path.read_text(encoding="utf-8")) or {}


def releases(root):
    """Return the release that each commit of requirements.yml is, as the comment behind it says."""
    return dict(NOTED.findall((root / "requirements.yml").read_text(encoding="utf-8")))


def pinned_at(root, entry):
    """Return the name of an entry and the release that it pins. A folder of the repository pins what it holds."""
    if entry.get("type") != "dir":
        return entry["name"].rsplit("/", 1)[-1].removesuffix(".git"), releases(root).get(str(entry.get("version")), "")
    folder = next((above / entry["name"] for above in root.resolve().parents if (above / entry["name"] / "galaxy.yml").is_file()), None)
    if folder is None:
        return entry["name"], ""
    sibling = load(folder / "galaxy.yml")
    return f"{sibling['namespace']}.{sibling['name']}", str(sibling["version"])


def bound(name, asked):
    """Return the bound of a dependency, and what is wrong with it."""
    try:
        limits = SpecifierSet(asked)
    except InvalidSpecifier:
        return None, f"galaxy.yml: {name} asks for {asked!r}, which is no bound"
    if {limit.operator for limit in limits} != {">=", "<"}:
        return None, f"galaxy.yml: {name} asks for {asked!r}, and has to ask for >=x.y.z,<next-major"
    return limits, None


def pins(root):
    """Return what is wrong with the pins of the dependencies."""
    needed = load(root / "galaxy.yml").get("dependencies") or {}
    pinned = dict(pinned_at(root, entry) for entry in load(root / "requirements.yml").get("collections") or [])
    for name, asked in needed.items():
        limits, wrong = bound(name, asked)
        if wrong:
            yield wrong
        if name not in pinned:
            yield f"requirements.yml: {name} has no pin"
        elif not pinned[name]:
            yield f"requirements.yml: {name} has to be at a full commit, with its release as a comment: version: <commit> # 1.2.3"
        elif limits is not None and Version(pinned[name]) not in limits:
            yield f"requirements.yml: {name} is at {pinned[name]}, outside {asked}"


def roles(root):
    """Return what is wrong with what the roles ask for."""
    floor = load(root / "meta" / "runtime.yml")["requires_ansible"].removeprefix(">=")
    for file in sorted(root.glob("roles/*/meta/main.yml")):
        meta, name = load(file), file.parent.parent.name
        asked = str(meta["galaxy_info"].get("min_ansible_version"))
        if asked != floor:
            yield f"{name}: min_ansible_version is {asked}, and meta/runtime.yml asks for {floor}"
        if any("version" in entry for entry in meta.get("dependencies") or [] if isinstance(entry, dict)):
            yield f"{name}: a role dependency carries a version, which belongs in requirements.yml"


def commit_of(repository, release):
    """Return the commit that a release of a repository is. An annotated tag is an object of its own, and names it."""
    asked = ["git", "ls-remote", repository, f"refs/tags/{release}", f"refs/tags/{release}^{{}}"]
    listed = subprocess.run(asked, check=False, capture_output=True, text=True).stdout.splitlines()
    return listed[-1].split("\t")[0] if listed else None


def unresolved(root):
    """Return the pins whose release is another commit in their repository."""
    noted = releases(root)
    for entry in load(root / "requirements.yml").get("collections") or []:
        pinned = str(entry.get("version"))
        if entry.get("type") == "dir" or pinned not in noted:
            continue
        repository = entry["name"].removeprefix("git+").split("#", 1)[0]
        there = commit_of(repository, noted[pinned])
        if there != pinned:
            yield f"requirements.yml: {noted[pinned]} of {repository} is {there or 'not there'}, and not {pinned}"


def main():
    """Print every fault, and end in an error when there is one."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resolve-git", action="store_true", help="ask each repository whether its release is that commit")
    parser.add_argument("--root", type=pathlib.Path, default=pathlib.Path(__file__).resolve().parent.parent, help="folder of the collection")
    given = parser.parse_args()
    faults = [*pins(given.root), *roles(given.root), *(unresolved(given.root) if given.resolve_git else [])]
    for fault in faults:
        print(fault, file=sys.stderr)
    if faults:
        sys.exit(1)
    print("pins: ok")


if __name__ == "__main__":
    main()
