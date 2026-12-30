//go:build !linux

package main

import "os"

func semanticSupportedOS() bool { return false }

func readSemanticSettingsFile() (semanticSettings, bool, error) {
	return semanticSettings{}, false, errProfileMissing
}

func writeSemanticSettingsFile(semanticSettings) error {
	return errSemanticStorage
}

func readSemanticIndexFile() (*semanticIndex, error) {
	return nil, errProfileMissing
}

func writeSemanticIndexFile(*semanticIndex) error {
	return errSemanticStorage
}

func deleteSemanticIndexFile() error {
	return errSemanticStorage
}

func purgeSemantic(string) error { return os.ErrPermission }
