# lint_common

Lint what every repository has, whatever its languages.

Runs the hooks of `.pre-commit-config.yaml` and checks links and anchors inside the repository, the spelling of the
documentation and the share of comments. It leaves out the hooks that the screen, the gate before this one, has run,
and the linter of a language that has a role of its own in this run.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `lint_common_tracked` | list of str | `ci_deployment_lint_tracked` | The repository's own files. |
| `lint_common_hooks_file` | str | `ci_deployment_lint_hooks_file` | The hooks' file, or nothing. |
| `lint_common_hook_ids` | list of str | `ci_deployment_lint_hook_ids` | The ids of the hooks in it. |
| `lint_common_languages` | list of str | `ci_deployment_lint_languages` | The lint roles that run for this repository. |
| `lint_common_skipped_hooks` | list of str | `[]` | Ids of hooks to leave out. |
| `lint_common_markdown_enabled` | bool | `true` | Run the hook markdownlint-cli2. |
| `lint_common_links_enabled` | bool | `true` | Check links and anchors inside the repository. |
| `lint_common_spelling_enabled` | bool | `true` | Check the spelling of the documentation. |
| `lint_common_comment_budget` | int | `40` | Most comment lines of a file, in per cent. 0 turns the check off. |
| `lint_common_comment_budget_total` | int | `25` | Most comment lines of the repository, in per cent. |
| `lint_common_comment_budget_min_lines` | int | `50` | Lines that a file needs before its own share is judged. |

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
