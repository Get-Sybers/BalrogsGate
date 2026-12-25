//go:build slow

package greet

import (
	"strings"
	"testing"
)

// Runs only with the build tag `slow`, the set the gate is asked to add.
func TestGreetLongName(t *testing.T) {
	t.Parallel()
	name := strings.Repeat("a", 1<<16)
	if got := Greet(name); len(got) == len(greeting)+2+len(name) {
		t.Errorf("Greet of a long name is %d bytes long", len(got))
	}
}
