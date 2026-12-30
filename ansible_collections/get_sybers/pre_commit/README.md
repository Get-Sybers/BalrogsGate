# get_sybers.pre_commit

All linting of a repository. The languages are found by the files they are managed with, such
as `go.mod` or `galaxy.yml`, and each is linted with the role of its name,
`pre_commit_<language>`. `reusable-gate-lint.yml`, the gate Lint of BalrogsGate, runs the
plays from its own commit, so a repository that calls the gate installs nothing.

| Playbook | Does |
| --- | --- |
| `find_languages` | Finds the languages and hands them to a workflow, as the jobs of a matrix |
| `lint_repository` | Lints everything that is found, side by side, or with `LINT_ONLY` one part of it alone |
| `install_environments` | Settles what the environments of tox-ansible are installed from, before Unit and Integration run them |
| `install_tools` | Gives a machine the `jq` and the `yq` of GitHub's runner, in the versions that the runner has |

| Role | Does |
| --- | --- |
| `pre_commit_find` | Finds the languages and adds each folder of them to the inventory |
| `pre_commit_unit` | Holds what the lint roles share: the account, the clone, the tools, the reports |
| `pre_commit_common` | Lints what every repository has: hooks, Markdown, links, spelling, documents that keep up and say what is, the changelog, comments, tracking markers |
| `pre_commit_go` | Lints one Go module |
| `pre_commit_ansible` | Lints one Ansible collection |
| `pre_commit_container` | Lints the Dockerfiles |
| `pre_commit_environments` | Makes the environments of tox-ansible from lists with checksums |
| `pre_commit_tools` | Reads from GitHub's list which versions the runner has, and installs the ones that a machine has not |

## Installing it

The collections of BalrogsGate are released together, and one entry installs them all:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs them. From then on
the name is all that counts: a playbook imports `get_sybers.pre_commit.lint_repository`, and a
play takes a role by `get_sybers.pre_commit.<role>`.

## Linting a repository

`lint_repository` is run from the root of BalrogsGate, which is its project: `ansible.cfg`,
and an inventory directory that takes every value from the environment the workflow sets.
From there:

```bash
CI_SOURCE=/path/to/checkout CI_WORK=/path/to/work \
  ansible-playbook get_sybers.pre_commit.lint_repository
```

The inventory reads the `LINT_*` variables that `reusable-gate-lint.yml` sets, one to
each of its inputs, and `LINT_ONLY`, the `unit` of a job that `find_languages` has listed,
such as `pre_commit_go/tools/one`. `--check` finds the languages, names every file that is missing and
writes nothing. `--skip-tags install` lints with what an earlier run has installed.

What the lint roles share is set once, as a variable of the collection, and each role
takes it up in its own `defaults/`. The inventory sets the first two, and `pre_commit_find`
gives the others to every host that it adds:

| Variable | Meaning |
| --- | --- |
| `pre_commit_source` | Absolute path of the checkout |
| `pre_commit_work` | Absolute path of the folder to work in |
| `pre_commit_commit` | Commit of the checkout |
| `pre_commit_role` | Role that lints the host |
| `pre_commit_folder` | Folder that the host stands for, `.` for the root |
| `pre_commit_files` | Files that the language was found by |
| `pre_commit_tracked` | The repository's own files |
| `pre_commit_hooks_file` | Hooks' file, or nothing |
| `pre_commit_hook_ids` | Ids of the hooks in it |
| `pre_commit_linters` | Versions that it pins, by repository |
| `pre_commit_languages` | Roles that lint this repository |

The play runs on Linux and needs `sudo`: root makes the account `balrogsgate-lint`, which
runs whatever the repository brings along and has no rights beyond its own folder. Each
task that changes its account says so, and `ansible.cfg` lets no other do it. The README
of `pre_commit_unit` has the whole table. `CI_WORK` has to lie where that account can go, so
not in a home that is closed to others.

## Checking it

`make conform` runs every check of the collection: the hooks with ansible-lint, the pins,
the changelog, the build, the sanity and unit tests, and the Molecule scenarios. Each role
has a scenario that passes and one that has to fail. They make the account `balrogsgate-lint`
on the machine they run on, and need Go, `gh`, `sudo` and a token in `CI_GITHUB_TOKEN`.
