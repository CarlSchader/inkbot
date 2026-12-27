//go:build linux

package main

import (
	"os"
	"runtime"
	"strings"
	"syscall"
)

// Every path component (including the library root) is opened relative to
// an already checked directory. Do not follow links, block opening a FIFO,
// or accept a second link to a file from elsewhere on the filesystem.
func libraryChild(parent *os.File, name string, dir bool) (*os.File, error) {
	if name == "" || name == "." || name == ".." || strings.Contains(name, "/") {
		return nil, os.ErrInvalid
	}
	flags := syscall.O_RDONLY | syscall.O_NOFOLLOW | syscall.O_CLOEXEC | syscall.O_NONBLOCK | syscall.O_NOCTTY
	if dir {
		flags |= syscall.O_DIRECTORY
	}
	fd, err := syscall.Openat(int(parent.Fd()), name, flags, 0)
	runtime.KeepAlive(parent)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), name)
	info, err := f.Stat()
	if err != nil || (!dir && (!info.Mode().IsRegular() || info.Sys().(*syscall.Stat_t).Nlink != 1)) {
		f.Close()
		return nil, os.ErrInvalid
	}
	return f, nil
}
