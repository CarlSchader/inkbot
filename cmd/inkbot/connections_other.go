//go:build !linux

package main

import "net/http"

func connectionHandler(b *bridge) (http.Handler, func()) {
	return b, b.close
}
