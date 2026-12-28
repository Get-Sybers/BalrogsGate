# merge_cases

Run every test case of a repository, and hold each to what it has to show.

A case is a branch `case/<gate>-<mistake>`: the default branch with one mistake. The gate is a stage, such as `lint` or
`unit`, and the checks of a stage are shown as `Lint / technology / task`. The role starts the CI of the default
branch and of each case with the token of a run in that very repository, so no token of one repository opens another. It
waits for all of them, and then the default branch has to be green, and each case

1. has to be refused by the gate in its name, and by no other,
2. has to have started nothing behind that gate, and
3. has to have its reason in the log of that gate.

The reason stands in the commit message of the case, on a line of its own:

```text
docs: point to the guide

Refused-because: docs/guide.md
```

A run tests the branch as it is, and not merged with the default branch as a pull request does.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `merge_cases_repository` | str | Required | The repository with the cases as owner/name. |
| `merge_cases_branch` | str | Required | The default branch, which has no mistake in it. |
| `merge_cases_token` | str | Required | The token of a run in that repository. It has to be allowed to manage workflow runs and to read the contents. |
| `merge_cases_api` | str | `https://api.github.com` | The address of GitHub's REST API. |
| `merge_cases_workflow` | str | `ci.yml` | The file name of the workflow that calls the gates. |
| `merge_cases_prefix` | str | `case/` | What the name of a branch begins with that is a case. |
| `merge_cases_order` | list | `screen`, `lint`, `build`, `unit`, `vuln`, `integration` | The stages that open the next one, in their order. |
| `merge_cases_required` | str | `all_green` | The job that waits for all gates. |
| `merge_cases_trailer` | str | `Refused-because` | The line in a commit message that says what the log of the gate has to say. |
| `merge_cases_attempts` | int | `160` | How often a run is asked whether it has ended. |
| `merge_cases_delay` | int | `15` | The seconds between two of these. |

## Contract

| | |
| --- | --- |
| Outcome | The clean branch is green and every mistake is refused where it has to be, or a failure that says which is not. |
| Fails for | A case that is let through, refused by another gate or for another reason, or not named or explained; a run that does not end. |
| Idempotent | No: each run starts the cases again, which is what it is for. |
| Dry run | It finds the cases, holds them to their name and their reason, and starts nothing. |
| Rollback | None is needed. The runs that it has started end by themselves. |
| Privileges | None on the machine. The token needs `actions: write` and `contents: read` in the repository with the cases. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
