# pre_commit_ansible

Lint one Ansible collection.

Runs ansible-lint with the collection's own toolchain, in a virtual environment and a home of its own. A part of the
standard layout is linted where its file is: the pins with `scripts/check_pins.py`, the changelog with
`changelogs/config.yaml`, and the sanity tests with `tox-ansible.ini`. Nothing is built: that is for the gate Build.

ansible-lint reads every file of the repository once, however many collections are in it. The first collection is linted
together with all that is in none, and each other one by its folder.

The collection needs an `ansible.cfg`, beside it or at the root, a `requirements.yml`, and a `test-requirements.txt`
or `requirements.txt`, beside it or at the root. That file is the toolchain: `ansible-core`, `ansible-lint`, what the parts above
are checked with, and every package that comes along, each at one version and with its checksums. The environments of the sanity
tests are made by `pre_commit_environments`.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_ansible_source` | str | `pre_commit_source` | Absolute path of the checkout. |
| `pre_commit_ansible_tracked` | list of str | `pre_commit_tracked` | The repository's own files. |
| `pre_commit_ansible_linters` | dict | `pre_commit_linters` | The versions that the hooks' file pins, by repository. |
| `pre_commit_ansible_folder` | str | `pre_commit_folder` | The folder of the collection. |
| `pre_commit_ansible_python_version` | str | `3.13` | The version of Python that the toolchain runs on. |

## Contract

| | |
| --- | --- |
| Outcome | A report to each check. |
| Fails for | A collection without one of its files, each of which is named, a linter without a version, a toolchain that lacks a tool or a checksum, or one that cannot be installed. |
| Idempotent | Does not apply: it deploys nothing. |
| Dry run | Names every file that is missing, installs nothing and runs no linter. |
| Rollback | None is needed: it writes only below `pre_commit_work`, and that folder can be deleted. |
| Privileges | It never becomes root itself. It becomes `pre_commit_unit_account` for whatever the repository has a say in, for which it needs `sudo`; `pre_commit_unit` makes that account. |
| Dependencies | `pre_commit_unit`, and `pre_commit_environments` for sanity tests. |

`molecule test --all` runs its scenarios.
