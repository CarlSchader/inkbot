//go:build !linux

package main

import (
	"context"
	"os"
)

func (*historyStore) apply(context.Context, historyRequest) (historyThread, *problem) {
	return historyThread{}, &problem{403, "Local chat history is unavailable."}
}

func purgeHistory(string) error { return os.ErrPermission }
