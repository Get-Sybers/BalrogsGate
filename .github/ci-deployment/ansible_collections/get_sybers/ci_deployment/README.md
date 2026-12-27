# Get-Sybers CI deployment collection

`get_sybers.ci_deployment.plan` selects a technology gate and writes only the
boolean `run` to a step-owned GitHub output file.
`get_sybers.ci_deployment.release_preflight` checks the release event, tag,
ancestry and staged release adapter files without deploying anything.
`get_sybers.ci_deployment.rules` reads the rules GitHub enforces and fails when
the default branch does not require `all_green`, or when a file under
`.github/rulesets/` is not the ruleset of its name on GitHub. It changes nothing.
`get_sybers.ci_deployment.tool_pins` holds the tools a repository pins against
their latest releases, and raises them when it is told to.
`get_sybers.ci_deployment.lint_repository` finds the languages of a repository by the
files they are managed with and lints each with the role of its name,
`lint_<language>`, side by side. `reusable-gate-lint.yml` runs it, from its own commit
and without a manifest.

Install from GitHub through a manifest pinned to an immutable BalrogsGate `vX.Y.Z` release tag
(see `templates/ci-deployment/requirements.yml`):
`ansible-galaxy collection install --offline -r requirements.yml -p <path>`.
Every entry point can be statically imported with `ansible.builtin.import_playbook`
or run by FQCN. Put `<path>` on `ANSIBLE_COLLECTIONS_PATH`.
Use an explicit localhost inventory (`-i localhost,`).

The GitHub workflow supplies its candidate checkout in `CI_SOURCE`, plus
GitHub-generated event/ref/SHA and PR parent metadata. The `ci_context` role
checks the metadata against Git and creates an in-memory local inventory. The
other roles use that inventory, not any inventory supplied by a PR.
See the BalrogsGate caller implementation guide for adoption and trust requirements.

## Linting a repository

`lint_repository` has a project of its own two folders above this collection,
`.github/ci-deployment/`: `ansible.cfg`, and an inventory directory that takes every
value from the environment the workflow sets. From there:

```bash
CI_SOURCE=/path/to/checkout CI_WORK=/path/to/work \
  ansible-playbook get_sybers.ci_deployment.lint_repository
```

The inventory reads the `LINT_*` variables that `reusable-gate-lint.yml` sets, one to
each of its inputs. `--check` finds the languages, names every file that is missing and
writes nothing. `--skip-tags install` lints with what an earlier run has installed.

What the lint roles share is set once, as a variable of the collection, and each role
takes it up in its own `defaults/`. The inventory sets the first two, and `lint_find`
gives the others to every host that it adds:

| Variable | Meaning |
| --- | --- |
| `ci_deployment_lint_source` | Absolute path of the checkout |
| `ci_deployment_lint_work` | Absolute path of the folder to work in |
| `ci_deployment_lint_commit` | Commit of the checkout |
| `ci_deployment_lint_role` | Role that lints the host |
| `ci_deployment_lint_folder` | Folder that the host stands for, `.` for the root |
| `ci_deployment_lint_files` | Files that the language was found by |
| `ci_deployment_lint_tracked` | The repository's own files |
| `ci_deployment_lint_hooks_file` | Hooks' file, or nothing |
| `ci_deployment_lint_hook_ids` | Ids of the hooks in it |
| `ci_deployment_lint_linters` | Versions that it pins, by repository |
| `ci_deployment_lint_languages` | Roles that lint this repository |

The play runs on Linux and needs `sudo`: root makes the account `balrogsgate-lint`, which
runs whatever the repository brings along and has no rights beyond its own folder. Each
task that changes its account says so, and `ansible.cfg` lets no other do it. The README
of `lint_unit` has the whole table. `CI_WORK` has to lie where that account can go, so
not in a home that is closed to others.

`make molecule` runs the scenarios of these roles, one that passes and one that has to
fail to each. They leave out Molecule's second run, which the Ansible
standards ask for to prove a deployment: these roles deploy nothing. They make the same
account on the machine they run on. They need `requirements.txt`, `molecule-requirements.txt`, Go, `gh` and a
token in `CI_GITHUB_TOKEN`.
