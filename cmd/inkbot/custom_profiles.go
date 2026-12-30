package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"syscall"
)

type customActiveRecord struct {
	Preset string `json:"preset"`
}

func customProfilesPath(create bool) (string, error) {
	config, err := profileConfigDir(create)
	if err != nil {
		return "", err
	}
	dir := filepath.Join(config, customProfilesDir)
	return dir, checkProfileDir(dir, create, true)
}

func encodeCustomActive(slug string) ([]byte, error) {
	if !customSlugPattern.MatchString(slug) {
		return nil, errProfileName
	}
	data, err := json.Marshal(customActiveRecord{Preset: slug})
	if err != nil {
		return nil, errProfileStorage
	}
	return append(data, '\n'), nil
}

func decodeCustomActive(raw []byte) (string, bool) {
	var r customActiveRecord
	if json.Unmarshal(raw, &r) != nil || !customSlugPattern.MatchString(r.Preset) {
		return "", false
	}
	canonical, err := encodeCustomActive(r.Preset)
	if err != nil || !bytes.Equal(canonical, raw) {
		return "", false
	}
	return r.Preset, true
}

func activeCustomPreset() (string, error) {
	dir, err := customProfilesPath(false)
	if errors.Is(err, errProfileMissing) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	data, err := readPrivateProfile(filepath.Join(dir, customActiveFile))
	if errors.Is(err, errProfileMissing) {
		return "", nil
	}
	if err != nil {
		return "", err
	}
	slug, ok := decodeCustomActive(data)
	if !ok {
		return "", errProfileStorage
	}
	return slug, nil
}

func syncDirPath(dir string) bool {
	f, err := os.Open(dir)
	if err != nil {
		return false
	}
	defer f.Close()
	err = f.Sync()
	return err == nil || errors.Is(err, syscall.EINVAL)
}

func writeCustomActive(slug string) error {
	if slug == "" {
		return clearCustomActive()
	}
	data, err := encodeCustomActive(slug)
	if err != nil {
		return err
	}
	dir, err := customProfilesPath(true)
	if err != nil {
		return err
	}
	path := filepath.Join(dir, customActiveFile)
	if err := savePrivateProfile(path, data, func(old []byte) bool {
		_, ok := decodeCustomActive(old)
		return ok
	}); err != nil {
		return err
	}
	if !syncDirPath(dir) {
		return errProfileStorage
	}
	return nil
}

func clearCustomActive() error {
	dir, err := customProfilesPath(false)
	if errors.Is(err, errProfileMissing) {
		return nil
	}
	if err != nil {
		return err
	}
	path := filepath.Join(dir, customActiveFile)
	data, err := readPrivateProfile(path)
	if errors.Is(err, errProfileMissing) {
		return nil
	}
	if err != nil {
		return err
	}
	if _, ok := decodeCustomActive(data); !ok {
		return errProfileExisting
	}
	if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
		return errProfileStorage
	}
	if !syncDirPath(dir) {
		return errProfileStorage
	}
	return nil
}

func listCustomPresets() ([]providerProfile, error) {
	dir, err := customProfilesPath(false)
	if errors.Is(err, errProfileMissing) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, errProfileStorage
	}
	var slugs []string
	for _, entry := range entries {
		name := entry.Name()
		if name == customActiveFile || strings.HasPrefix(name, ".pending-") {
			continue
		}
		slug, ok := strings.CutSuffix(name, ".json")
		if !ok || !customSlugPattern.MatchString(slug) {
			continue
		}
		slugs = append(slugs, slug)
	}
	sort.Strings(slugs)
	if len(slugs) > maxCustomProfiles {
		slugs = slugs[:maxCustomProfiles]
	}
	out := make([]providerProfile, 0, len(slugs))
	for _, slug := range slugs {
		p, err := loadProviderProfile("custom:" + slug)
		if err != nil {
			continue
		}
		out = append(out, p)
	}
	return out, nil
}

func countCustomPresets() (int, error) {
	dir, err := customProfilesPath(false)
	if errors.Is(err, errProfileMissing) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return 0, errProfileStorage
	}
	n := 0
	for _, entry := range entries {
		name := entry.Name()
		if name == customActiveFile || strings.HasPrefix(name, ".pending-") {
			continue
		}
		if slug, ok := strings.CutSuffix(name, ".json"); ok && customSlugPattern.MatchString(slug) {
			n++
		}
	}
	return n, nil
}

func deleteCustomPreset(slug string) error {
	if !customSlugPattern.MatchString(slug) {
		return errProfileName
	}
	path, err := providerProfilePath("custom:"+slug, false)
	if err != nil {
		return err
	}
	data, err := readPrivateProfile(path)
	if err != nil {
		return err
	}
	s, err := decodeProfile("custom:"+slug, data)
	if err != nil {
		return errProfileExisting
	}
	if _, err := s.profile("custom:" + slug); err != nil {
		return errProfileExisting
	}
	// Clear a stale active pointer before removing the preset file so a
	// crash or subsequent -provider custom startup can never dangle.
	active, err := activeCustomPreset()
	if err != nil {
		return err
	}
	if active == slug {
		if err := clearCustomActive(); err != nil {
			return err
		}
	}
	if err := os.Remove(path); err != nil {
		if os.IsNotExist(err) {
			return errProfileMissing
		}
		return errProfileStorage
	}
	if !syncDirPath(filepath.Dir(path)) {
		return errProfileStorage
	}
	return nil
}

// Resolve -provider custom at bridge startup: honor active named preset if
// present, otherwise fall back to the legacy custom.json profile.
func loadStartupProviderProfile(name string) (providerProfile, error) {
	if name == "custom" {
		slug, err := activeCustomPreset()
		if err != nil {
			return providerProfile{}, err
		}
		if slug != "" {
			return loadProviderProfile("custom:" + slug)
		}
	}
	return loadProviderProfile(name)
}
