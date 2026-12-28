# pre_commit_environments

Make the environments of tox-ansible from lists with checksums.

By itself, tox-ansible puts the newest version of every tool into an environment, takes `ansible-core` from a branch that
moves, and `ansible-test` installs more by version alone. None of it is checked. This role has the packages of an environment
for each supported `ansible-core`, and of what `ansible-test` installs, every one with its checksums. tox-ansible documents
that [any setting of an environment can be overridden](https://github.com/ansible/tox-ansible/blob/main/docs/configuration.md),
and that is how tox gets them:

- `deps` is the list, and nothing else. For unit and integration tests it also has the packages of the collection's own lists
  that BalrogsGate's do not have.
- `commands_pre` installs the collection as it is released, with the `ansible-galaxy` of the environment.
- For sanity tests every package is fetched once and checked, and `pip.conf` allows no other source from then on. So
  `ansible-test` finds what it installs, and cannot reach anything else.

A collection that needs another one lists it in `requirements.yml`, and the Python packages of its plugins in
`requirements.txt`. What is missing there fails the tests by its name, instead of coming unseen.

`.github/scripts/environments.rb` writes the lists in `files/`, and the weekly update runs it. A new `ansible-core` is a row
in that script.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_environments_names` | list of str | Required | The environments as tox-ansible names them, such as `unit-py3.13-2.21`. |
| `pre_commit_environments_target` | path | A folder of the host below `pre_commit_work` | Absolute path of the folder that gets what they are made of. |
| `pre_commit_environments_source` | path | `pre_commit_source` | Absolute path of the checkout. |
| `pre_commit_environments_folder` | str | `pre_commit_folder` | Folder of the collection in it. |
| `pre_commit_environments_installer` | str | pip's own repository | Address of the repository of pip's installer, which `ansible-test` starts from. |
| `pre_commit_environments_output` | path | Required by `workflow` | Absolute path of the file that a step gives its environment in. |
| `pre_commit_environments_delay` | int | `15` | Seconds before a request that failed is made again. |
| `pre_commit_environments_owner` | str | The user of the run | Owner of what is written. |
| `pre_commit_environments_group` | str | The group of that user | Group of what is written. |

## Contract

| | |
| --- | --- |
| Outcome | `lists/` has one list to each environment. For sanity tests there are also `packages/`, `pip.conf` and the installer of pip. The fact `__pre_commit_environments_override` is what tox has to find in `TOX_OVERRIDE`. |
| Fails for | An `ansible-core` that there is no list for, a package of the collection without an exact version or a checksum, and a download with another checksum. |
| Entry points | `main`, and `workflow` after it, which hands the settings to the steps of a workflow. |
| Idempotent | Does not apply: it deploys nothing. |
| Dry run | Checks the inputs and the lists of the collection. |
| Rollback | Remove the folder. |
| Privileges | None. It never escalates. |
| Dependencies | None. The Pythons of the environments have to be on the `PATH`, with pip. |

`molecule test --all` runs its scenarios.
