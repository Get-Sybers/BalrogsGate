# lint_unit

Give a host its own clone of a repository to lint.

What the lint roles share, and what each of them declares as its dependency. The role itself makes the folders of a
host and clones the checkout at its commit. The lint roles use its other task files, each with the variable of a loop:

| File | In | Does |
| --- | --- | --- |
| `check.yml` | `lint_unit_check` | Runs one linter, writes a report, and goes on after a failure |
| `tool.yml` | `lint_unit_tool` | Downloads a release, held to its checksum, and puts its program on the path |
| `download.yml`, `program.yml` | `lint_unit_tool` | The two halves of `tool.yml` |
| `verdict.yml` | | Fails the host when a check has failed |

A linter runs without the token of the run. No module runs one, so `check.yml` is the one place that runs a command
for it.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `lint_unit_source` | str | `ci_deployment_lint_source` | Absolute path of the checkout that is linted. |
| `lint_unit_commit` | str | `ci_deployment_lint_commit` | Full commit of the checkout. |
| `lint_unit_work` | str | `ci_deployment_lint_work` | Absolute path of a folder to work in. |
| `lint_unit_place` | str | Below `lint_unit_work` | The folder of this host alone. |
| `lint_unit_checkout` | str | Below `lint_unit_place` | Its clone of the checkout. |
| `lint_unit_temp` | str | Below `lint_unit_place` | Its folder for what a check writes. |
| `lint_unit_bin` | str | Below `lint_unit_work` | The folder of the programs, which comes first on the path of a check. |
| `lint_unit_downloads` | str | Below `lint_unit_work` | The folder of the releases that were downloaded. |
| `lint_unit_programs` | str | Below `lint_unit_work` | The folder that they are unpacked into. |
| `lint_unit_reports` | str | Below `lint_unit_work` | The folder of the reports, one to a check. |
| `lint_unit_owner` | str | The user of the run | Owner of the files that are written. |
| `lint_unit_group` | str | The group of that user | Group of the files that are written. |
| `lint_unit_command` | list of str | `env --unset=CI_GITHUB_TOKEN` | What stands in front of every check. |
| `lint_unit_environment` | dict | The clone, the temporary folder and the path | The environment of every check. |

## Contract

| | |
| --- | --- |
| Outcome | A clone at `lint_unit_checkout`. After a check, a report whose first line is `passed` or `failed`. |
| Fails for | A path that is not absolute, a commit that is not whole, or a release that differs from its checksum. |
| Idempotent | Yes. A second run changes nothing. |
| Dry run | Names the folders it would make, and clones nothing. |
| Rollback | None is needed: it writes only below `ci_deployment_lint_work`, and that folder can be deleted. |
| Privileges | None. It never escalates. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
