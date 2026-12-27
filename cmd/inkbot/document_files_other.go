//go:build !linux

package main

import "os"

// The tablet library requires Linux descriptor-relative access. Desktop
// preview and chat still work without the filesystem tools.
func libraryChild(*os.File, string, bool) (*os.File, error) {
	return nil, os.ErrPermission
}
