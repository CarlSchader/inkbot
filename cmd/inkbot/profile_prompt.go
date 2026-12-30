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

type profilePrompt func(label string, hidden bool) (string, error)

type profilePrompts struct {
	ask        profilePrompt
	pickRouter func() (string, error) // empty ID requests the ordinary manual prompt
}

// Never accept piped answers or fall back to echoing a key if stty isn't
// available. Only the one-shot configuration commands use a terminal.
func newProfilePrompt(loader openRouterLoader) (profilePrompts, error) {
	state, err := profileStty("-g")
	if err != nil || state == "" {
		return profilePrompts{}, errProfileTTY
	}
	input := bufio.NewReaderSize(os.Stdin, 8192)
	return profilePrompts{
		ask: func(label string, hidden bool) (string, error) {
			if hidden {
				return withProfileTerminal(state, []string{"-echo"}, func(interrupt <-chan os.Signal) (string, error) {
					return hiddenProfileInput(input, label, interrupt)
				})
			}
			return profileLine(input, label)
		},
		pickRouter: func() (string, error) { return pickOpenRouter(input, state, loader) },
	}, nil
}

func configureProviderProfile(name string) error {
	if !validProfileTarget(name) {
		return errProfileName
	}
	prompts, err := newProfilePrompt(openRouterCatalog)
	if err != nil {
		return err
	}
	fmt.Fprintf(os.Stderr, "Configure %s (replaces this saved profile only). Ctrl+C cancels.\n\n%s\n\n", name, terminalPrivacyNotice)
	settings, err := promptProviderSettings(name, prompts)
	if err != nil {
		return err
	}
	if name == "openrouter" {
		if err := confirmSetup(prompts.ask, "Save OpenRouter model "+settings.Model+"?"); err != nil {
			return err
		}
	}
	if err := saveProviderProfile(name, settings); err != nil {
		return err
	}
	if name == "custom" {
		_ = clearCustomActive()
	}
	fmt.Printf("Saved %s settings locally. To use them, run inkbot.sh start %s.\n", name, name)
	return nil
}

func promptProviderSettings(name string, prompts profilePrompts) (providerSettings, error) {
	ask := prompts.ask
	var s providerSettings
	if name == "live" {
		model, err := ask("Claude model ID (Enter for default): ", false)
		if err != nil {
			return s, err
		}
		s.Model = model
		s.APIKey, err = ask("Anthropic API key (hidden): ", true)
		return s, err
	}
	var err error
	if name == "openrouter" && prompts.pickRouter != nil {
		s.Model, err = prompts.pickRouter()
		if err != nil {
			return s, err
		}
	}
	fromCatalog := s.Model != ""
	if !fromCatalog {
		s.Model, err = ask("Model ID: ", false)
		if err != nil {
			return s, err
		}
	}
	if !modelID.MatchString(s.Model) || name == "openrouter" && !validOpenRouterID(s.Model) {
		return s, errProfileModel
	}
	tools := `Allow document tools and web search for this profile?
Choose n to disable both. Choosing y respects your tablet’s Document access and Web settings.`
	if fromCatalog {
		tools = "Selected OpenRouter model: " + s.Model + "\n" + tools
	}
	s.Tools, err = profileToggle(ask, tools)
	if err != nil {
		return s, err
	}
	label := "Provider API key (hidden): "
	if isCustomProvider(name) {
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
	if err == nil && name == "openrouter" && (s.APIKey == "" || strings.Contains(s.Model, s.APIKey)) {
		return providerSettings{}, errors.New("enter a separate OpenRouter API key at the hidden prompt")
	}
	return s, err
}

func profileToggle(ask profilePrompt, label string) (bool, error) {
	answer, err := ask(label+" [Y/n] ", false)
	if err != nil {
		return false, err
	}
	switch strings.ToLower(answer) {
	case "", "y", "yes":
		return true, nil
	case "n", "no":
		return false, nil
	}
	return false, errors.New("answer yes or no")
}

func profileStty(options ...string) (string, error) {
	cmd := exec.Command("stty", options...)
	cmd.Stdin = os.Stdin
	cmd.Env = []string{"LC_ALL=C"}
	data, err := cmd.Output()
	return strings.TrimSpace(string(data)), err
}

func profileLine(input *bufio.Reader, label string) (string, error) {
	if _, err := fmt.Fprint(os.Stderr, label); err != nil {
		return "", errProfileCancel
	}
	line, err := input.ReadSlice('\n')
	if err != nil {
		return "", errProfileCancel
	}
	return strings.TrimSuffix(string(line[:len(line)-1]), "\r"), nil
}

// Restore the exact terminal state on selection, cancellation and interruption.
func withProfileTerminal(state string, options []string, read func(<-chan os.Signal) (string, error)) (value string, err error) {
	interrupt := make(chan os.Signal, 1)
	signal.Notify(interrupt, os.Interrupt, syscall.SIGTERM, syscall.SIGHUP, syscall.SIGTSTP, syscall.SIGQUIT)
	defer signal.Stop(interrupt)
	defer func() {
		if _, restoreErr := profileStty(state); restoreErr != nil {
			value, err = "", errors.New("could not restore the terminal; run stty sane and retry")
		}
		fmt.Fprintln(os.Stderr)
	}()
	if _, err := profileStty(options...); err != nil {
		return "", errProfileTTY
	}
	return read(interrupt)
}

func hiddenProfileInput(input *bufio.Reader, label string, interrupt <-chan os.Signal) (string, error) {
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
