# merge_rules

Compare the rules that GitHub enforces with the required check and the rule files.

It fails when the default branch does not require `all_green` from GitHub Actions, or when a file below
`.github/rulesets/` is not the ruleset of its name on GitHub. Every difference is named in one failure. A parameter that
GitHub adds by itself is no difference, and who may pass a rule by is compared only when the token is shown it.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `merge_rules_source` | path | `pull_request_source` | Absolute path of the checkout with the rule files. |
| `merge_rules_repository` | str | Required | The repository as owner/name. |
| `merge_rules_branch` | str | Required | The default branch. |
| `merge_rules_api` | str | `https://api.github.com` | The address of GitHub's REST API. |
| `merge_rules_token` | str | Empty | A token to read the rules with. The inventory supplies it. |
| `merge_rules_required` | str | `all_green` | The status check that the default branch has to require. |
| `merge_rules_integration` | int | `15368` | The app that has to report it, GitHub Actions. |
| `merge_rules_directory` | str | `.github/rulesets` | The folder of the rule files. |

## Contract

| | |
| --- | --- |
| Outcome | The rules in force are those of the repository, or a failure that names every difference. |
| Fails for | A difference, a rule file that is no ruleset, and rules that cannot be read. |
| Idempotent | Yes: it only reads. |
| Dry run | The same as a run. |
| Rollback | None is needed. To apply a ruleset is the owner's step. |
| Privileges | None on the machine. The token may read the repository. |
| Dependencies | None. It runs on the host that `get_sybers.pull_request.pull_request_context` adds. |

`molecule test --all` runs its scenarios.
