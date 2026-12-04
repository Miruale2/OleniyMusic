//go:build !linux

package media

// Non-Linux hosts detect insufficient space through write failures.
func FreeSpace(string) (uint64, error) { return ^uint64(0), nil }
