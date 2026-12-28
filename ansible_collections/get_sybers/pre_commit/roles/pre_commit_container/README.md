# pre_commit_container

Lint the Dockerfiles of a repository.

Runs hadolint over every Dockerfile and Containerfile, and holds each image that one takes from outside to a digest. With `pre_commit_container_version_argument` each of them holds its
version as vX.Y.Z, and a pull request that changes one has to raise it.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_container_source` | str | `pre_commit_source` | Absolute path of the checkout. |
| `pre_commit_container_tracked` | list of str | `pre_commit_tracked` | The repository's own files. |
| `pre_commit_container_files` | list of str | `pre_commit_files` | The Dockerfiles among them. |
| `pre_commit_container_version_argument` | str | Empty | The build argument that holds an image's version. Without one no version is asked for. |
| `pre_commit_container_event` | str | `push` | The GitHub event. Only a pull request has a base to compare an image with. |

## Contract

| | |
| --- | --- |
| Outcome | A report to each check that is enabled. |
| Fails for | Never for a check: `pre_commit_unit` keeps the verdict. It fails for a tool that cannot be installed. |
| Idempotent | Does not apply: it deploys nothing. |
| Dry run | Installs nothing and runs no linter. |
| Rollback | None is needed: it writes only below `pre_commit_work`, and that folder can be deleted. |
| Privileges | It never becomes root itself. It becomes `pre_commit_unit_account` for whatever the repository has a say in, for which it needs `sudo`; `pre_commit_unit` makes that account. |
| Dependencies | `pre_commit_unit`. |

`molecule test --all` runs its scenarios.
