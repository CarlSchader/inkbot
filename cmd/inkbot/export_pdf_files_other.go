//go:build !linux

package main

import "context"

func commitExportPDF(context.Context, *exportTicket) (string, *problem) {
	return "", exportUnavailable
}
