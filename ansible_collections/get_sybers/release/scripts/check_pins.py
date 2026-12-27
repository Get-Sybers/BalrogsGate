"""Hold the pins of this collection together.

Every dependency of galaxy.yml has a bound and an exact pin inside it in requirements.yml, every role asks for the
ansible-core of meta/runtime.yml, and no role dependency carries a version. With --resolve-git each repository is asked
for its tag or commit.
"""
import argparse
import pathlib
import re
import subprocess
import sys

import yaml
from packaging.specifiers import InvalidSpecifier, SpecifierSet
from packaging.version import InvalidVersion, Version

COMMIT = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")


def load(path):
    """Return what a YAML file holds."""
    return yaml.safe_load(path.read_text(encoding="utf-8")) or {}


def pinned_at(root, entry):
    """Return the name and the version that an entry pins. A folder of the repository pins what it holds."""
    if entry.get("type") != "dir":
        return entry["name"].rsplit("/", 1)[-1].removesuffix(".git"), str(entry.get("version", ""))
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
        elif limits is not None and not COMMIT.fullmatch(pinned[name]):
            try:
                inside = Version(pinned[name]) in limits
            except InvalidVersion:
                yield f"requirements.yml: {name} is at {pinned[name]!r}, which is no version and no whole commit"
                continue
            if not inside:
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


def unresolved(root):
    """Return the pins that their repositories do not have."""
    for entry in load(root / "requirements.yml").get("collections") or []:
        if entry.get("type") == "dir":
            continue
        wanted, version = entry["name"].removeprefix("git+").split("#", 1)[0], str(entry["version"])
        command = ["git", "ls-remote", "--exit-code", wanted]
        command += [] if COMMIT.fullmatch(version) else [f"refs/tags/{version}"]
        if subprocess.run(command, check=False, stdout=subprocess.DEVNULL).returncode:
            yield f"requirements.yml: {wanted} has no {version}"


def main():
    """Print every fault, and end in an error when there is one."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resolve-git", action="store_true", help="ask each repository for its tag or commit")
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
