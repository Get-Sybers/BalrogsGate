//go:build tools

// Package tools names the program that the gate Vuln builds from this module, so that go mod tidy keeps it.
package tools

import _ "golang.org/x/vuln/cmd/govulncheck"
