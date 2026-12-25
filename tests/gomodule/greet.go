// Package greet is the module BalrogsGate's own CI runs its Go gate on.
package greet

//go:generate go run ./cmd/gen

// Version is the version CHANGELOG.md names.
const Version = "0.0.1"

// Greet returns the greeting for a name.
func Greet(name string) string {
	return greeting + ", " + name
}
