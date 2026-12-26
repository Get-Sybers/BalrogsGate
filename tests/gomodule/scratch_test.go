package greet

import "testing"

// FuzzThird is broken on purpose, for a throwaway pull request.
func FuzzThird(f *testing.F) {
	f.Add([]byte("abc"))
	f.Fuzz(func(_ *testing.T, name []byte) {
		_ = Third(name)
	})
}
