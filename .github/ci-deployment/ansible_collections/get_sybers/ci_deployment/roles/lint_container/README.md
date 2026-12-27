# lint_container

Lint the Dockerfiles of a repository.

Runs hadolint over every Dockerfile and Containerfile. With `lint_container_version_argument` each of them holds its
version as vX.Y.Z, and a pull request that changes one has to raise it.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `lint_container_tracked` | list of str | `ci_deployment_lint_tracked` | The repository's own files. |
| `lint_container_files` | list of str | `ci_deployment_lint_files` | The Dockerfiles among them. |
| `lint_container_version_argument` | str | Empty | The build argument that holds an image's version. Without one no version is asked for. |
| `lint_container_event` | str | `push` | The GitHub event. Only a pull request has a base to compare an image with. |

## Contract

| | |
| --- | --- |
| Outcome | A report to each check that is enabled. |
| Fails for | Never for a check: `lint_unit` keeps the verdict. It fails for a tool that cannot be installed. |
| Idempotent | Yes. No scenario runs it twice, because it deploys nothing. |
| Dry run | Installs nothing and runs no linter. |
| Rollback | None is needed: it writes only below `ci_deployment_lint_work`, and that folder can be deleted. |
| Privileges | It never becomes root itself. It becomes `lint_unit_account` for whatever the repository has a say in, for which it needs `sudo`; `lint_unit` makes that account. |
| Dependencies | `lint_unit`. |

`molecule test --all` runs its scenarios.
