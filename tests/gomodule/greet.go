// Package greet is the module BalrogsGate's own CI runs its Go gate on.
package greet

//go:generate go run ./cmd/gen

// Version is the version CHANGELOG.md names.
const Version = "0.0.2"

// Greet returns the greeting for a name.
func Greet(name string) string {
	return greeting + ", " + name
}

// GetGreeting is here to be refused: an exported Get name.
func GetGreeting() string {
	return greeting
}
