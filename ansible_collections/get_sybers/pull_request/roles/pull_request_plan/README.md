# pull_request_plan

Decide whether the technology gate has to run, and write the decision.

It compares a pull request with its base and a push with the commit before it. A change of a workflow always runs the
gate, and so do a schedule, a run by hand and a push whose earlier commit is gone. Without `pull_request_plan_paths` the
gate depends on every file that is neither documentation nor in `pull_request_plan_not_needed`. With it, every tracked file
has to be in one of the two lists or be documentation: the plan fails on one that is not, on every event, and names it.

On a pull request it also writes `untested`, the changed files that no job of CI runs: those that
`pull_request_plan_not_run` names, each with its reason, and every changed workflow that does not start on a pull request.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pull_request_plan_source` | path | `pull_request_source` | Absolute path of the checkout. |
| `pull_request_plan_event` | str | `pull_request_event` | The name of the event. |
| `pull_request_plan_sha` | str | `pull_request_sha` | The full commit that is judged. |
| `pull_request_plan_base` | str | `pull_request_base` | The full commit that it is compared with, or nothing. |
| `pull_request_plan_paths` | str | Empty | What the gate depends on, one pattern to a line. |
| `pull_request_plan_not_needed` | str | Empty | What it does not depend on, one pattern to a line. |
| `pull_request_plan_not_run` | str | Empty | What no job can run, a pattern and the reason to a line. |
| `pull_request_plan_output` | path | Required | Absolute path of the file that the decision is written to. |
| `pull_request_plan_owner` | str | The user of the run | Owner of that file. |
| `pull_request_plan_group` | str | The group of that user | Group of that file. |

## Contract

| | |
| --- | --- |
| Outcome | Two lines in `pull_request_plan_output`: `run=true` or `run=false`, and `untested=` with a list as JSON. |
| Fails for | A tracked file without a rule, a pattern that is not plain, and a changed workflow that cannot be read. It writes nothing then. |
| Idempotent | Yes: the file is not written again when it holds the same. |
| Dry run | Says that it would write the file. |
| Rollback | None is needed: it writes one file, which can be deleted. |
| Privileges | None. |
| Dependencies | None. It runs on the host that `pull_request_context` adds. |

`molecule test --all` runs its scenarios.
