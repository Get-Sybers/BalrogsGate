# The stand-in Go module

The stages of BalrogsGate's own CI find this module and run on it. Before a release so do
`reusable-go.yml`, `reusable-fuzz.yml`, `reusable-version.yml` and `reusable-go-archives.yml`.
The module is as small as a caller can be and still give every step something to do:

| Step of the gate | What it finds here |
| --- | --- |
| Structure, gofmt, `go vet`, `go mod tidy`, golangci-lint | `greet.go` and `.golangci.yml` |
| Build and test on each platform | `greet_test.go` |
| Build-tag sets | `slow_test.go`, which builds with the tag `slow` only |
| Other platforms with cgo off | the same package, built for Windows and macOS |
| `go generate` changes nothing | `greeting_gen.go`, written by `cmd/gen` from `greeting.txt` |
| The version to release | `CHANGELOG.md` and the `Version` constant |
| The archives of a release | `.goreleaser.yaml`, which builds `cmd/gen` for Linux and Windows |

Nothing imports it and nothing is released from it.
