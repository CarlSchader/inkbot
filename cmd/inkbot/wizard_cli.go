package main

import (
	"errors"
	"os"
	"strings"
)

// Show these before a one-click choice, including saved profiles and the
// dedicated ChatGPT login. The browser and terminal share the same wording.
const localChatNotice = `On supported tablets, History is on by default, even in demo. InkBot stores
text, ink, replies, activity times and page references locally without encryption.
Turning off saving in Chats → Settings deletes all chats for this document
and provider profile. Ordinary live questions include up to five recent
exchanges from the active chat, even with saving off.`

const webSearchNotice = `Exa replaces DuckDuckGo for Web search. There is no fallback.
Setup does not approve Exa. Saved Web Off stays off. If asked on the tablet,
choose Use Exa or Keep Web off, then tap Send again. This includes upgrades
from the old Web On setting. In live chats with tools and Web on, even
local models can ask InkBot to send Exa terms from your chat or notes.
Exa sees your IP address and any date filter. Search needs no API key.
Extra model requests may cost more. Web can change OpenRouter routes and prices.
To opt out later, tap Sharing → Web: On → Turn off. Your choice applies across providers.`

const documentAccessNotice = `Saved text, Search library and Saved images are on by default in live chats
with tools. For ordinary questions, models may request excerpts from other
saved documents and images of one saved page per question, including scans
or handwriting from other files, without preview.
Check Sharing → Document access before sending. Turning off Saved text blocks
all three. Choices persist across chats, providers and restarts.
Tools → Circle limits saved reads to a box. Crop image and Attach view need
separate approval each time.
Tools → Review saved content (when available): Preview reads locally.
Send once includes your draft and reviewed content without earlier messages,
automatic location details, Web or document tools. Your history setting still
applies. Sending can cost extra.`

const terminalPrivacyNotice = localChatNotice + `

Ordinary live questions can include recent chat, ink and notebook location.
` + documentAccessNotice + `

` + webSearchNotice

const setupMenu = `
InkBot · Choose one connection
  1  ChatGPT plan   Uses your plan allowance or permitted credits. Browser sign-in.
  2  Claude API     Billed by Anthropic, separate from Claude subscriptions.
  3  OpenAI API     API billing, separate from your ChatGPT plan.
  4  OpenRouter     API billing; may route data to other providers.
  5  Custom server  Use only a trusted OpenAI-compatible server. HTTP is not encrypted.
  6  Offline demo   No account, model requests or web searches.

` + terminalPrivacyNotice + `

No provider fallback. Wait for each prompt; Ctrl+C cancels.
Choose 1–6 or q to quit: `

// The calling shell captures stdout. Only main may print the selected mode,
// and only after successful confirmation, authorization or a full settings save.
func runSetupCLI() (string, error) {
	prompts, err := newProfilePrompt(openRouterCatalog)
	if err != nil {
		return "", err
	}
	return chooseSetupMode(prompts, func() error {
		dir, err := configDir()
		if err != nil {
			return err
		}
		return loginInBrowser(dir)
	})
}

func chooseSetupMode(prompts profilePrompts, login func() error) (string, error) {
	ask := prompts.ask
	choice, err := ask(setupMenu, false)
	if err != nil {
		return "", err
	}
	mode := strings.ToLower(strings.TrimSpace(choice))
	if len(mode) == 1 && mode[0] >= '1' && mode[0] <= '6' {
		mode = [...]string{"chatgpt", "live", "openai", "openrouter", "custom", "demo"}[mode[0]-'1']
	}
	if mode == "" || mode == "q" {
		return "", errProfileCancel
	}
	if !validSetupMode(mode) {
		return "", errors.New("invalid choice; restart setup and select a listed connection")
	}
	if mode == "demo" {
		return mode, nil
	}
	// A profile can be replaced by another local setup while this prompt is
	// waiting. Don't activate a different account or overwrite the change.
	before := settingsFile(mode)
	checkCurrent := func() error {
		now := settingsFile(mode)
		if (before == nil && now == nil) || (before != nil && now != nil && os.SameFile(before, now) &&
			before.ModTime().Equal(now.ModTime()) && before.Size() == now.Size()) {
			return nil
		}
		return errors.New("the selected settings changed during setup; start again")
	}
	if setupModeSaved(mode) {
		action := "replace these settings"
		if mode == "chatgpt" {
			action = "sign in through OpenAI again"
		}
		answer, err := ask("1 Use this provider’s saved settings now  ·  2 "+action+"  ·  q Cancel: ", false)
		if err != nil {
			return "", err
		}
		switch answer {
		case "1":
			if err := checkCurrent(); err != nil {
				return "", err
			}
			return mode, nil
		case "2": // Explicit replacement or reauthorization.
		default:
			return "", errProfileCancel
		}
	} else if before != nil && mode != "chatgpt" {
		// Don't ask for a new key if the old file cannot be replaced safely.
		return "", errProfileExisting
	}
	if mode == "chatgpt" {
		if err := confirmSetup(ask, "Continue with ChatGPT in a browser on your computer?"); err != nil {
			return "", err
		}
		if err := checkCurrent(); err != nil {
			return "", err
		}
		if err := login(); err != nil {
			return "", err
		}
		return mode, nil
	}
	stream := true
	if mode == "custom" {
		stream, err = profileToggle(ask, "Request streamed replies? Choose n for a non-streaming server.")
		if err != nil {
			return "", err
		}
	}
	settings, err := promptProviderSettings(mode, prompts)
	if err != nil {
		return "", err
	}
	settings.DisableStreaming = !stream
	confirmation := "Save this profile on the tablet and use it now? This replaces only this provider’s settings."
	if mode == "openrouter" {
		confirmation = "OpenRouter model: " + settings.Model + "\n" + confirmation
	}
	if err := confirmSetup(ask, confirmation); err != nil {
		return "", err
	}
	if err := checkCurrent(); err != nil {
		return "", err
	}
	if err := saveSetupProfile(mode, settings); err != nil {
		return "", err
	}
	return mode, nil
}

func confirmSetup(ask profilePrompt, label string) error {
	answer, err := ask(label+" [y/N] ", false)
	if err != nil {
		return err
	}
	if strings.EqualFold(answer, "y") || strings.EqualFold(answer, "yes") {
		return nil
	}
	return errProfileCancel
}
