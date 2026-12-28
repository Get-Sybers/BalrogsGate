# release_preflight

Refuse a staged release that is no protected tag of a commit on the default branch, or lacks a script.

It runs before any right is granted: before a script of the repository runs and before a deployment is possible. It
configures no environment of GitHub, asks for no credential, runs none of the scripts and deploys nothing.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `release_preflight_source` | path | `pull_request_source` | Absolute path of the checkout. |
| `release_preflight_event` | str | `pull_request_event` | The name of the event. |
| `release_preflight_ref` | str | `pull_request_ref` | The full ref of the event. |
| `release_preflight_sha` | str | `pull_request_sha` | The full commit of the event. |
| `release_preflight_protected` | str | Required | `true` where GitHub protects the ref. |
| `release_preflight_artifact` | str | Required | What the build makes, as a path below the checkout. |

## Contract

| | |
| --- | --- |
| Outcome | The release may go on, or a failure that says what is missing. |
| Fails for | Anything but the push of a protected `v` tag, a tag of another commit, a commit that is not on `main`, and an adapter of the repository, for `lint`, `test`, `build` or `deploy`, that is missing, a link or unreadable. |
| Idempotent | Yes: it only reads. |
| Dry run | The same as a run. |
| Rollback | None is needed. |
| Privileges | None. |
| Dependencies | None. It runs on the host that `get_sybers.pull_request.pull_request_context` adds. |

`molecule test --all` runs its scenarios.
