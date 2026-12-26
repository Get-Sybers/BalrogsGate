package greet

// Third returns the third byte of a name. It is broken on purpose, for a throwaway pull request.
func Third(name []byte) byte {
	if len(name) == 0 {
		return 0
	}
	return name[2]
}
