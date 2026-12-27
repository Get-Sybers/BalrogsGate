# get_sybers.lint

All linting of a repository. The play finds the languages by the files they are managed
with, such as `go.mod` or `galaxy.yml`, and lints each with the role of its name,
`lint_<language>`, side by side. `reusable-gate-lint.yml`, the lint gate of BalrogsGate,
runs it from its own commit, so a repository that calls the gate installs nothing.

| Role | Does |
| --- | --- |
| `lint_find` | Finds the languages and adds each folder of them to the inventory |
| `lint_unit` | Holds what the lint roles share: the account, the clone, the tools, the reports |
| `lint_common` | Lints what every repository has: hooks, Markdown, links, spelling, comments |
| `lint_go` | Lints one Go module |
| `lint_ansible` | Lints one Ansible collection |
| `lint_container` | Lints the Dockerfiles |

## Installing it

As every collection, from its GitHub repository at the tag of a release:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/lint/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs it. From then on
its name is all that counts: a playbook imports `get_sybers.lint.lint_repository`, and a
play takes a role by `get_sybers.lint.<role>`.

## Linting a repository

`lint_repository` is run from the root of BalrogsGate, which is its project: `ansible.cfg`,
and an inventory directory that takes every value from the environment the workflow sets.
From there:

```bash
CI_SOURCE=/path/to/checkout CI_WORK=/path/to/work \
  ansible-playbook get_sybers.lint.lint_repository
```

The inventory reads the `LINT_*` variables that `reusable-gate-lint.yml` sets, one to
each of its inputs. `--check` finds the languages, names every file that is missing and
writes nothing. `--skip-tags install` lints with what an earlier run has installed.

What the lint roles share is set once, as a variable of the collection, and each role
takes it up in its own `defaults/`. The inventory sets the first two, and `lint_find`
gives the others to every host that it adds:

| Variable | Meaning |
| --- | --- |
| `lint_source` | Absolute path of the checkout |
| `lint_work` | Absolute path of the folder to work in |
| `lint_commit` | Commit of the checkout |
| `lint_role` | Role that lints the host |
| `lint_folder` | Folder that the host stands for, `.` for the root |
| `lint_files` | Files that the language was found by |
| `lint_tracked` | The repository's own files |
| `lint_hooks_file` | Hooks' file, or nothing |
| `lint_hook_ids` | Ids of the hooks in it |
| `lint_linters` | Versions that it pins, by repository |
| `lint_languages` | Roles that lint this repository |

The play runs on Linux and needs `sudo`: root makes the account `balrogsgate-lint`, which
runs whatever the repository brings along and has no rights beyond its own folder. Each
task that changes its account says so, and `ansible.cfg` lets no other do it. The README
of `lint_unit` has the whole table. `CI_WORK` has to lie where that account can go, so
not in a home that is closed to others.

## Checking it

`make conform` runs every check of the collection: the hooks with ansible-lint, the pins,
the changelog, the build, the sanity and unit tests, and the Molecule scenarios. Each role
has a scenario that passes and one that has to fail. They leave out Molecule's second run,
which the Ansible standards ask for to prove a deployment: these roles deploy nothing. They
make the account `balrogsgate-lint` on the machine they run on, and need Go, `gh`, `sudo`
and a token in `CI_GITHUB_TOKEN`.
