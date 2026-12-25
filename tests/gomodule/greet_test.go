package greet

import "testing"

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
