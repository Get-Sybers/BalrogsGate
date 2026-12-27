# pull_request_context

Hold a checkout against the event of GitHub, and add it to the inventory.

Every other role of this kind works on the host that this one adds: `pr-<number>` for a pull request and `ci-event` for
any other event, in the group `ci_candidate`. No data of a pull request can name another host. For a pull request the
checkout has to be the merge commit that GitHub proposes, with both of its parents.

What is sensitive goes into neither the environment nor a command line, but into a file that `ansible-vault` has encrypted.
It is loaded with `no_log` into `pull_request_secrets`, so it cannot stand in for an input that was validated. A pull request
is never given it, and a file that is not encrypted fails every event.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pull_request_context_source` | path | Required | Absolute path of the checkout. |
| `pull_request_context_event` | str | Required | The name of the event. |
| `pull_request_context_ref` | str | Required | The full ref of the event. |
| `pull_request_context_sha` | str | Required | The full commit of the event. |
| `pull_request_context_pr_number` | str | Empty | The number of the pull request. |
| `pull_request_context_pr_base` | str | Empty | The full commit of its base. |
| `pull_request_context_pr_head` | str | Empty | The full commit of its head. |
| `pull_request_context_before` | str | Empty | The full commit before a push. |
| `pull_request_context_vault_file` | str | Empty | Absolute path of the encrypted file. One that is not there is no fault. |
| `pull_request_context_group` | str | `ci_candidate` | The group that the candidate is added to. |

## Contract

| | |
| --- | --- |
| Outcome | One host in the inventory of this run, with the variables that the collection's README lists. |
| Fails for | An event, a ref or a commit that is missing or malformed, a checkout of another commit, and a file that cannot be decrypted. |
| Idempotent | Yes: it changes nothing on any machine. |
| Dry run | The same as a run. |
| Rollback | None is needed. |
| Privileges | None. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
