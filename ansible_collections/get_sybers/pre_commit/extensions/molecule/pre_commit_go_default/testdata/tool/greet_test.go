package tool

import "testing"

func TestGreet(t *testing.T) {
	if got, want := Greet("you"), "Hello, you"; got != want {
		t.Errorf("Greet = %q, want %q", got, want)
	}
}
