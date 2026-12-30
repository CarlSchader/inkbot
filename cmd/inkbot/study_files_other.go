//go:build !linux

package main

import (
	"context"
	"os"
)

func (*studyStore) loadDeck(context.Context, string) (*studyDeck, *problem) {
	return nil, &problem{403, "Local study storage is unavailable."}
}

func (*studyStore) saveDeck(context.Context, string, studyDeck) *problem {
	return &problem{403, "Local study storage is unavailable."}
}

func (*studyStore) clearDeck(context.Context, string) *problem {
	return &problem{403, "Local study storage is unavailable."}
}

func purgeStudy(string) error { return os.ErrPermission }
