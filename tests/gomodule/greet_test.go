package greet

import (
	"strings"
	"testing"
)

func TestGreet(t *testing.T) {
	t.Parallel()
	cases := map[string]string{
		"world": "Hello, world",
		"":      "Hello, ",
	}
	for name, want := range cases {
		t.Run(name, func(t *testing.T) {
			t.Parallel()
			if got := Greet(name); got != want {
				t.Errorf("Greet(%q) = %q, want %q", name, got, want)
			}
		})
	}
}

// FuzzGreet: whatever the name, it stands at the end of the greeting.
func FuzzGreet(f *testing.F) {
	f.Add("world")
	f.Fuzz(func(t *testing.T, name string) {
		if got := Greet(name); !strings.HasSuffix(got, name) {
			t.Errorf("Greet(%q) = %q", name, got)
		}
	})
}
