# pre_commit_go

Lint one Go module.

Holds one module to its structure, gofmt, `go vet`, `go mod tidy` and golangci-lint, with the version of Go that
`go.mod` names and the version of golangci-lint that the hooks' file pins. The release of golangci-lint is held to
GitHub's record of who built it.

The module needs its `go.sum`, unless it requires nothing, and a `.golangci.yml` in its folder, in one above it, at
the root or under `.github/`.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_go_source` | str | `pre_commit_source` | Absolute path of the checkout. |
| `pre_commit_go_tracked` | list of str | `pre_commit_tracked` | The repository's own files. |
| `pre_commit_go_linters` | dict | `pre_commit_linters` | The versions that the hooks' file pins, by repository. |
| `pre_commit_go_folder` | str | `pre_commit_folder` | The folder of the module. |
| `pre_commit_go_vet_flags` | list of str | `[]` | Extra flags for go vet. |
| `pre_commit_go_tags` | list of str | `[]` | Sets of build tags that golangci-lint also runs with, the tags of one joined by commas. |
| `pre_commit_go_get_accessors_enabled` | bool | `false` | Accept exported Get names, for a module that mirrors a foreign API. |
| `pre_commit_go_token` | str | Empty | Token to read who built golangci-lint. The inventory supplies it. |

## Contract

| | |
| --- | --- |
| Outcome | A report to each check. |
| Fails for | A module without one of its files, each of which is named, a linter without a version, or a release that its own project did not build. |
| Idempotent | Yes. No scenario runs it twice, because it deploys nothing. |
| Dry run | Names every file that is missing, installs nothing and runs no linter. |
| Rollback | None is needed: it writes only below `pre_commit_work`, and that folder can be deleted. |
| Privileges | It never becomes root itself. It becomes `pre_commit_unit_account` for whatever the repository has a say in, for which it needs `sudo`; `pre_commit_unit` makes that account. |
| Dependencies | `pre_commit_unit`. |

`molecule test --all` runs its scenarios.
