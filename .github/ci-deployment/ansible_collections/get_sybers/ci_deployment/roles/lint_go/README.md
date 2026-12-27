# lint_go

Lints one Go module: its structure, gofmt, `go vet`, `go mod tidy` and golangci-lint
at the version in the hooks' file. It uses the Go version that `go.mod` names.

The module needs a `go.sum`, unless it requires nothing, and a `.golangci.yml` in its
folder, in one above it, at the root or under `.github/`.
