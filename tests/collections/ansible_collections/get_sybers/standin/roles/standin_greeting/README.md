# standin_greeting

Write a greeting to a file.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `standin_greeting_name` | str | `world` | Who is greeted. |
| `standin_greeting_path` | path | `/tmp/get_sybers.standin.standin_greeting` | Absolute path of the file that the greeting is written to. |
| `standin_greeting_owner` | str | The user of the run | Owner of that file. |
| `standin_greeting_group` | str | The group of that user | Group of that file. |

## Contract

| | |
| --- | --- |
| Outcome | The file holds `Hello, <name>` and nothing else. |
| Fails for | A name that is empty, and a path that is not absolute. |
| Idempotent | Yes: the file is not written again when it holds the same. |
| Dry run | Says that it would write the file. |
| Rollback | None is needed: it writes one file, which can be deleted. |
| Privileges | None. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
