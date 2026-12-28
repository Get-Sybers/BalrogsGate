# pre_commit_find

Find the languages of a repository and add each folder of them to the inventory.

Finds each language of a repository by the files it is managed with, as the table in `vars/main.yml` says, and
adds every folder of it to the inventory of the run. Such a host carries what the lint roles share, the variables
`pre_commit_*` that the README of the collection lists.

With `tasks_from: jobs` it then writes down the same as the output `jobs` of a step: a list with the `technology`, the
`task` and the `unit` of each, for the matrix of a workflow. `pre_commit_find_only` takes such a `unit`, so that each job
lints its own.

A new language is a role named `pre_commit_<language>` and a row in that table. What lies below `testdata/`, `vendor/`,
`third_party/` or `node_modules/` is not the repository's own and is not looked at.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_find_source` | str | `pre_commit_source` | Absolute path of the checkout to search. |
| `pre_commit_find_group` | str | `pre_commit_units` | The inventory group that everything found is added to. |
| `pre_commit_find_only` | str | Empty | One folder of one language alone, as the name of its host. Empty, everything that is found. |
| `pre_commit_find_output` | path | `GITHUB_OUTPUT` | For `jobs`: absolute path of the file that a step gives its outputs in. |
| `pre_commit_find_owner` | str | The user of the run | For `jobs`: owner of that file. |
| `pre_commit_find_owner_group` | str | The group of that user | For `jobs`: group of that file. |
| `pre_commit_find_repository` | str | From `GITHUB_REPOSITORY` | For `jobs`: name of the repository, which what lies at its root is called by. |

## Contract

| | |
| --- | --- |
| Outcome | One host to each folder of each language in the group `pre_commit_find_group`. Nothing on the machine changes, but for the one file that `jobs` writes. |
| Fails for | A checkout that is not there, a hooks' file that is no list of repositories, a folder whose name cannot be that of a host, or a `pre_commit_find_only` that is not here. |
| Idempotent | Does not apply: it deploys nothing. |
| Dry run | Reads and adds as a real run does. |
| Rollback | None is needed: only `jobs` writes a file, and that is the step's own. |
| Privileges | None. It never escalates. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
