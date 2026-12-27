package main

import (
	"bufio"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"strings"
	"syscall"
)

var (
	errProfileTTY    = errors.New("configuration needs a private interactive terminal with stty; use SSH with a TTY or create the private JSON file instead")
	errProfileCancel = errors.New("configuration canceled; previous settings unchanged")
)

// Only the one-shot CLI uses a terminal. No key in argv, output, environment
// or shell input; never fall back to echoing a key if stty isn't available.
func configureProviderProfile(name string) error {
	if !validProfileName(name) {
		return errProfileName
	}
	state, err := profileStty("-g")
	if err != nil || state == "" {
		return errProfileTTY
	}
	fmt.Fprintf(os.Stderr, "Configure %s (replaces this saved profile only). Ctrl+C cancels.\n", name)
	input := bufio.NewReaderSize(os.Stdin, 8192)
	settings, err := promptProviderSettings(name, func(label string, hidden bool) (string, error) {
		if hidden {
			return hiddenProfileInput(input, label, state)
		}
		return profileLine(input, label)
	})
	if err != nil {
		return err
	}
	if err := saveProviderProfile(name, settings); err != nil {
		return err
	}
	fmt.Printf("Saved %s settings locally. To use them, run inkbot.sh start %s.\n", name, name)
	return nil
}

func promptProviderSettings(name string, ask func(string, bool) (string, error)) (providerSettings, error) {
	var s providerSettings
	model, err := ask("Model ID: ", false)
	if err != nil {
		return s, err
	}
	if !modelID.MatchString(model) {
		return s, errProfileModel
	}
	s.Model = model
	tools, err := ask("Enable document tools for a tool-capable model? [Y/n] ", false)
	if err != nil {
		return s, err
	}
	switch strings.ToLower(tools) {
	case "", "y", "yes":
		s.Tools = true
	case "n", "no":
	default:
		return s, errors.New("answer yes or no for document tools")
	}
	label := "Provider API key (hidden): "
	if name == "custom" {
		s.BaseURL, err = ask("Trusted API base URL including any /v1 prefix, without credentials: ", false)
		if err != nil {
			return s, err
		}
		if strings.HasPrefix(strings.ToLower(s.BaseURL), "http://") {
			confirm, err := ask("HTTP is unencrypted. Anyone on the network path can read or change notebook data, chat and the server key. Type YES to allow HTTP: ", false)
			if err != nil || confirm != "YES" {
				return s, errProfileCancel
			}
			s.AllowHTTP = true
		}
		if _, err := customEndpoint(s.BaseURL, s.AllowHTTP); err != nil {
			return s, err
		}
		label = "Server bearer key (hidden; blank for none): "
	}
	s.APIKey, err = ask(label, true)
	return s, err
}

func profileStty(option string) (string, error) {
	cmd := exec.Command("stty", option)
	cmd.Stdin = os.Stdin
	cmd.Env = []string{"LC_ALL=C"}
	data, err := cmd.Output()
	return strings.TrimSpace(string(data)), err
}

func profileLine(input *bufio.Reader, label string) (string, error) {
	fmt.Fprint(os.Stderr, label)
	line, err := input.ReadSlice('\n')
	if err != nil {
		return "", errProfileCancel
	}
	return strings.TrimSuffix(string(line[:len(line)-1]), "\r"), nil
}

func hiddenProfileInput(input *bufio.Reader, label, state string) (value string, err error) {
	// Restore the exact terminal state on normal return and interruption.
	interrupt := make(chan os.Signal, 1)
	signal.Notify(interrupt, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGTSTP)
	defer signal.Stop(interrupt)
	defer func() {
		if _, restoreErr := profileStty(state); restoreErr != nil {
			value, err = "", errors.New("could not restore the terminal; run stty echo and retry")
		}
		fmt.Fprintln(os.Stderr)
	}()
	if _, err := profileStty("-echo"); err != nil {
		return "", errProfileTTY
	}
	type result struct {
		line string
		err  error
	}
	done := make(chan result, 1)
	go func() {
		line, err := profileLine(input, label)
		done <- result{line, err}
	}()
	select {
	case r := <-done:
		return r.line, r.err
	case <-interrupt:
		return "", errProfileCancel
	}
}
