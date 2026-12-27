//go:build !linux

package main

import (
	"context"
	"errors"
)

// Desktop previews and managed installations have no self-update authority.
type stagedUpdate struct{}

var errUpdatePlatform = errors.New("unsupported update platform")

func canUpdate() bool                                                 { return false }
func updateResult() string                                            { return "" }
func runUpdateJob() error                                             { return errUpdatePlatform }
func stageUpdate(context.Context, releaseInfo) (*stagedUpdate, error) { return nil, errUpdatePlatform }
func (*stagedUpdate) discard()                                        {}
func (*stagedUpdate) install(context.Context, string) error           { return errUpdatePlatform }
