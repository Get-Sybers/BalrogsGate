# pre_commit_common

Lint what every repository has, whatever its languages.

Runs the hooks of `.pre-commit-config.yaml` and checks links and anchors inside the repository, the spelling of the
documentation, whether it keeps up with the files and says what is, that Python packages and the images of workflows are
held to a checksum, the form of the changelog, the length and the share of comments, and that no marker of work that is
left stands in code or in a document. The linters for workflows are among the hooks. It leaves out the hooks that Screen,
the stage before this one, has run, and the linter of a language that has a role of its own.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_common_source` | str | `pre_commit_source` | Absolute path of the checkout. |
| `pre_commit_common_tracked` | list of str | `pre_commit_tracked` | The repository's own files. |
| `pre_commit_common_hooks_file` | str | `pre_commit_hooks_file` | The hooks' file, or nothing. |
| `pre_commit_common_hook_ids` | list of str | `pre_commit_hook_ids` | The ids of the hooks in it. |
| `pre_commit_common_languages` | list of str | `pre_commit_languages` | The lint roles that run for this repository. |
| `pre_commit_common_skipped_hooks` | list of str | `[]` | Ids of hooks to leave out. |
| `pre_commit_common_markdown_enabled` | bool | `true` | Run the hook markdownlint-cli2. |
| `pre_commit_common_links_enabled` | bool | `true` | Check links and anchors inside the repository. |
| `pre_commit_common_spelling_enabled` | bool | `true` | Check the spelling of the documentation. |
| `pre_commit_common_current_enabled` | bool | `true` | Check that the documents keep up with the files. |
| `pre_commit_common_changelog_enabled` | bool | `true` | Check that the changelog has the form that a release reads. |
| `pre_commit_common_plan_wording_enabled` | bool | `true` | Check that the documents tell of no plan and of no status. |
| `pre_commit_common_tracking_markers_enabled` | bool | `true` | Check that no marker of work that is left stands in code or in a document. |
| `pre_commit_common_event` | str | `push` | The GitHub event. Only a pull request has a base that says what it takes away. |
| `pre_commit_common_comment_block` | int | `3` | Most comment lines that stand in a row. 0 turns the check off, and that for banners with it. |
| `pre_commit_common_comment_budget` | int | `40` | Most comment lines of a file, in per cent. 0 turns the check off. |
| `pre_commit_common_comment_budget_total` | int | `25` | Most comment lines of the repository, in per cent. |
| `pre_commit_common_comment_budget_min_lines` | int | `50` | Lines that a file needs before its own share is judged. |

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
