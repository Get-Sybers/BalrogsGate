"""The two scripts that hold and raise the pins of the collection."""
import pathlib
import subprocess
import sys

import pytest

SCRIPTS = pathlib.Path(__file__).resolve().parents[2] / "scripts"
FIXTURE = {
    "galaxy.yml": "dependencies:\n  a.b: '>=1.2.0,<2.0.0'\n",
    "requirements.yml": "collections:\n  - name: {repository}\n    type: git\n    version: \"1.2.0\"\n",
    "meta/runtime.yml": "requires_ansible: '>=2.19.0'\n",
    "roles/r/meta/main.yml": "galaxy_info:\n  min_ansible_version: 2.19.0\ndependencies: []\n",
}


def run(name, root, *flags):
    """Run a script on a collection."""
    return subprocess.run([sys.executable, SCRIPTS / name, "--root", root, *flags], check=False, capture_output=True, text=True)


@pytest.fixture(name="collection")
def _collection(tmp_path):
    """Write a collection whose one dependency has three releases and a branch."""
    repository = tmp_path / "a.b.git"
    git = ["git", "-C", repository, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
    subprocess.run(["git", "init", "--quiet", repository], check=True)
    subprocess.run([*git, "commit", "--quiet", "--allow-empty", "--message", "x"], check=True)
    for tag in ("1.2.0", "1.10.0", "2.0.0"):
        subprocess.run([*git, "-c", "tag.gpgsign=false", "tag", tag], check=True)
    root = tmp_path / "collection"
    for path, text in FIXTURE.items():
        (root / path).parent.mkdir(parents=True, exist_ok=True)
        (root / path).write_text(text.replace("{repository}", str(repository)), encoding="utf-8")
    return root


def test_own_pins_hold():
    """The collection itself passes."""
    assert run("check_pins.py", SCRIPTS.parent).returncode == 0


def test_good_pins_hold(collection):
    """A pin inside its bound passes, and its repository has the tag."""
    result = run("check_pins.py", collection, "--resolve-git")
    assert result.returncode == 0, result.stderr


@pytest.mark.parametrize(("path", "old", "new", "said"), [
    ("galaxy.yml", ">=1.2.0,<2.0.0", "*", "which is no bound"),
    ("galaxy.yml", ">=1.2.0,<2.0.0", ">=1.2.0", "has to ask for"),
    ("galaxy.yml", "a.b", "a.c", "a.c has no pin"),
    ("requirements.yml", "1.2.0", "2.0.0", "outside"),
    ("requirements.yml", "1.2.0", "main", "no version and no whole commit"),
    ("requirements.yml", "1.2.0", "1.3.0", "has no 1.3.0"),
    ("roles/r/meta/main.yml", "2.19.0", "2.18.0", "min_ansible_version is 2.18.0"),
    ("roles/r/meta/main.yml", "[]", "[{role: x, version: 1.0.0}]", "carries a version"),
])
def test_bad_pins_fail(collection, path, old, new, said):
    """Every fault is named."""
    file = collection / path
    file.write_text(file.read_text(encoding="utf-8").replace(old, new), encoding="utf-8")
    result = run("check_pins.py", collection, "--resolve-git")
    assert result.returncode == 1
    assert said in result.stderr


def test_upgrade_stays_inside_the_bound(collection):
    """The highest release inside the bound is taken, and the rest of the file stays."""
    before = (collection / "requirements.yml").read_text(encoding="utf-8")
    assert run("upgrade_pins.py", collection).returncode == 0
    assert (collection / "requirements.yml").read_text(encoding="utf-8") == before.replace("1.2.0", "1.10.0")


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
