"""The two scripts that hold and raise the pins of the collection."""
import pathlib
import subprocess
import sys

import pytest

SCRIPTS = pathlib.Path(__file__).resolve().parents[2] / "scripts"
FIXTURE = {
    "galaxy.yml": "dependencies:\n  a.b: '>=1.2.0,<2.0.0'\n",
    "requirements.yml": "---\n# What it needs.\ncollections:\n  - name: {repository}\n    type: git\n    version: {1.2.0} # 1.2.0\n",
    "meta/runtime.yml": "requires_ansible: '>=2.19.0'\n",
    "roles/r/meta/main.yml": "galaxy_info:\n  min_ansible_version: 2.19.0\ndependencies: []\n",
}


def run(name, root, *flags):
    """Run a script on a collection."""
    return subprocess.run([sys.executable, SCRIPTS / name, "--root", root, *flags], check=False, capture_output=True, text=True)


@pytest.fixture(name="releases")
def _releases(tmp_path):
    """Make the one dependency, and return the commit of each release. The one of 1.10.0 is an annotated tag."""
    repository = tmp_path / "a.b.git"
    git = ["git", "-C", repository, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
    subprocess.run(["git", "init", "--quiet", repository], check=True)
    commits = {"repository": str(repository)}
    for release in ("1.2.0", "1.10.0", "1.11.0-rc1", "2.0.0"):
        subprocess.run([*git, "commit", "--quiet", "--allow-empty", "--message", release], check=True)
        subprocess.run([*git, "tag", *(["--annotate", "--message", "x"] if release == "1.10.0" else []), release], check=True)
        commits[release] = subprocess.run([*git, "rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()
    commits["object"] = subprocess.run([*git, "rev-parse", "refs/tags/1.10.0"], check=True, capture_output=True, text=True).stdout.strip()
    return commits


def filled(text, releases):
    """Return a text with the commits of the releases put in."""
    for name, commit in releases.items():
        text = text.replace("{" + name + "}", commit)
    return text


@pytest.fixture(name="collection")
def _collection(tmp_path, releases):
    """Write a collection that has this one dependency."""
    root = tmp_path / "collection"
    for path, text in FIXTURE.items():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(filled(text, releases), encoding="utf-8")
    return root


def test_own_pins_hold():
    """The collection itself passes."""
    assert run("check_pins.py", SCRIPTS.parent).returncode == 0


def test_good_pins_hold(collection):
    """A pin inside its bound passes, and its repository has that release at that commit."""
    result = run("check_pins.py", collection, "--resolve-git")
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize("fault", [
    ("galaxy.yml", ">=1.2.0,<2.0.0", "*", "which is no bound"),
    ("galaxy.yml", ">=1.2.0,<2.0.0", ">=1.2.0", "has to ask for"),
    ("galaxy.yml", "a.b", "a.c", "a.c has no pin"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "{2.0.0} # 2.0.0", "outside"),
    ("requirements.yml", "{1.2.0} # 1.2.0", '"1.2.0"', "has to be at a full commit, with its release as a comment"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "main # 1.2.0", "has to be at a full commit"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "{1.2.0}", "with its release as a comment"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "{1.2.0} # 1.10.0", "is {1.10.0}, and not {1.2.0}"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "{object} # 1.10.0", "is {1.10.0}, and not {object}"),
    ("requirements.yml", "{1.2.0} # 1.2.0", "{1.2.0} # 1.3.0", "is not there, and not {1.2.0}"),
    ("roles/r/meta/main.yml", "2.19.0", "2.18.0", "min_ansible_version is 2.18.0"),
    ("roles/r/meta/main.yml", "[]", "[{role: x, version: 1.0.0}]", "carries a version"),
])
def test_bad_pins_fail(collection, releases, fault):
    """Every fault is named."""
    path, old, new, said = (filled(text, releases) for text in fault)
    file = collection / path
    before = file.read_text(encoding="utf-8")
    file.write_text(before.replace(old, new), encoding="utf-8")
    assert file.read_text(encoding="utf-8") != before
    result = run("check_pins.py", collection, "--resolve-git")
    assert result.returncode == 1
    assert said in result.stderr


@pytest.mark.parametrize("pinned", ["{1.2.0} # 1.2.0", '"1.2.0"', "{1.2.0}"])
def test_upgrade_stays_inside_the_bound(collection, releases, pinned):
    """The commit of the highest release inside the bound is written with its name, and the rest of the file stays."""
    file = collection / "requirements.yml"
    text = file.read_text(encoding="utf-8")
    file.write_text(text.replace(filled("{1.2.0} # 1.2.0", releases), filled(pinned, releases)), encoding="utf-8")
    assert run("upgrade_pins.py", collection).returncode == 0
    raised = text.replace(filled("{1.2.0} # 1.2.0", releases), filled("{1.10.0} # 1.10.0", releases))
    assert file.read_text(encoding="utf-8") == raised
    assert run("check_pins.py", collection, "--resolve-git").returncode == 0
    assert run("upgrade_pins.py", collection).stdout == ""


@pytest.mark.parametrize(("version", "code"), [("1.4.0", 0), ("2.0.0", 1)])
def test_a_folder_pins_what_it_holds(collection, version, code):
    """A collection of the same repository has the version of its own galaxy.yml."""
    sibling = collection.parent / "ansible_collections" / "a" / "b"
    sibling.mkdir(parents=True)
    (sibling / "galaxy.yml").write_text(f"namespace: a\nname: b\nversion: {version}\n", encoding="utf-8")
    text = "collections:\n  - name: ansible_collections/a/b\n    type: dir\n"
    (collection / "requirements.yml").write_text(text, encoding="utf-8")
    assert run("check_pins.py", collection, "--resolve-git").returncode == code
    assert run("upgrade_pins.py", collection).returncode == 0
    assert (collection / "requirements.yml").read_text(encoding="utf-8") == text
