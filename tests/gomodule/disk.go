package greet

import "syscall"

// Space is here to be refused: a type that Windows does not have.
type Space = syscall.Statfs_t
