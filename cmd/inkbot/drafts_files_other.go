//go:build !linux

package main

import (
	"context"
	"os"
)

func (*draftStore) apply(context.Context, draftRequest) (any, *problem) {
	return nil, &problem{403, "Local draft queue is unavailable."}
}

func purgeDrafts(string) error { return os.ErrPermission }
