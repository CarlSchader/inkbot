//go:build !linux

package main

import "net/http"

type viewServer struct{}

func newViewServer() *viewServer    { return nil }
func (*viewServer) available() bool { return false }
func (*viewServer) close()          {}
func (*viewServer) serve(w http.ResponseWriter, _ *http.Request) {
	fail(w, http.StatusNotFound, "Page capture unavailable.")
}
