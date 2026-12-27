# lint_find

Find the languages of a repository and add each folder of them to the inventory.

Finds each language of a repository by the files it is managed with, as the table in `vars/main.yml` says, and
adds every folder of it to the inventory of the run. Such a host carries what the lint roles share, the variables
`ci_deployment_lint_*` that the README of the collection lists.

A new language is a role named `lint_<language>` and a row in that table. What lies below `testdata/`, `vendor/`,
`third_party/` or `node_modules/` is not the repository's own and is not looked at.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `lint_find_source` | str | `ci_deployment_lint_source` | Absolute path of the checkout to search. |
| `lint_find_group` | str | `lint_units` | The inventory group that everything found is added to. |

## Contract

| | |
| --- | --- |
| Outcome | One host to each folder of each language in the group `lint_find_group`. Nothing on the machine changes. |
| Fails for | A checkout that is not there, a hooks' file that is no list of repositories, or a folder whose name cannot be that of a host. |
| Idempotent | Yes. No scenario runs it twice, because it deploys nothing. |
| Dry run | Reads and adds as a real run does. |
| Rollback | None is needed: it writes nothing. |
| Privileges | None. It never escalates. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
