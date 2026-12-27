# lint_ansible

Lint one Ansible collection.

Runs ansible-lint over the repository and builds the collection, with the collection's own toolchain in a virtual
environment and a home of its own. A part of the standard layout is linted where its file is: the pins with
`scripts/check_pins.py`, the changelog with `changelogs/config.yaml`, and the sanity tests with `tox-ansible.ini`.

The collection needs an `ansible.cfg`, beside it or at the root, a `requirements.yml`, and a `test-requirements.txt`
or `requirements.txt`, beside it or at the root. Where that file pins ansible-core, its version counts.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `lint_ansible_source` | str | `ci_deployment_lint_source` | Absolute path of the checkout. |
| `lint_ansible_tracked` | list of str | `ci_deployment_lint_tracked` | The repository's own files. |
| `lint_ansible_linters` | dict | `ci_deployment_lint_linters` | The versions that the hooks' file pins, by repository. |
| `lint_ansible_folder` | str | `ci_deployment_lint_folder` | The folder of the collection. |
| `lint_ansible_core_version` | str | `2.21.5` | The version of ansible-core where the collection's toolchain pins none. |
| `lint_ansible_python_version` | str | `3.13` | The version of Python that the toolchain runs on. |

## Contract

| | |
| --- | --- |
| Outcome | A report to each check. |
| Fails for | A collection without one of its files, each of which is named, a linter without a version, or a toolchain that cannot be installed. |
| Idempotent | Yes. A second run changes nothing, and no check ends in another way than in the first. The report of the sanity tests is the one file that may differ: ansible-test lists what it installs, and the second time there is nothing. |
| Dry run | Names every file that is missing, installs nothing and runs no linter. |
| Rollback | None is needed: it writes only below `ci_deployment_lint_work`, and that folder can be deleted. |
| Privileges | It never becomes root itself. It becomes `lint_unit_account` for whatever the repository has a say in, for which it needs `sudo`; `lint_unit` makes that account. |
| Dependencies | `lint_unit`. |

`molecule test --all` runs its scenarios.
