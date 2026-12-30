// InkBot bridges the tablet's local Qt overlay to a single selected provider.
package main

import (
	"context"
	"errors"
	"flag"
	"log"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

const listenAddr = "127.0.0.1:47831"

func main() {
	if len(os.Args) > 1 && os.Args[1] == "setup" {
		if err := runSetup(os.Args[2:]); err != nil {
			log.Fatal(err)
		}
		return
	}
	if len(os.Args) == 2 {
		switch os.Args[1] {
		case "history-purge":
			if !runHistoryPurge() {
				log.Fatal("Could not safely remove local InkBot history. Check its directory and permissions.")
			}
			return
		case "health-check":
			if !runHealthCheck() {
				os.Exit(1)
			}
			return
		case "update-job":
			if runUpdateJob() != nil {
				log.Fatal("InkBot update did not complete.")
			}
			return
		case "claude-status":
			if !setupModeSaved("live") {
				log.Fatal("Claude settings missing or unsafe. Run InkBot setup.")
			}
			return
		case "chatgpt-login", "chatgpt-status", "chatgpt-logout":
			if err := runPlanCommand(os.Args[1]); err != nil {
				log.Fatal(err)
			}
			return
		}
	}
	demo := flag.Bool("demo", false, "test InkBot offline without any provider requests")
	plan := flag.Bool("chatgpt", false, "use the ChatGPT plan authorized via inkbot chatgpt-login (no API key)")
	provider := flag.String("provider", "", "use a saved profile: openai, openrouter or custom")
	check := flag.Bool("check-profile", false, "validate the selected profile offline, then exit")
	configure := flag.Bool("configure", false, "configure the selected profile interactively, then exit")
	flag.Parse()
	if flag.NArg() != 0 {
		log.Fatal("unexpected arguments; use -help for usage")
	}
	flag.Visit(func(f *flag.Flag) {
		if f.Name == "provider" && *provider == "" {
			log.Fatal(errProfileName)
		}
	})
	handler, err := selectBridge(*demo, *plan, *provider, *check, *configure)
	if err != nil {
		log.Fatal(err)
	}
	if handler == nil {
		return // offline profile command
	}
	handler.updates = localUpdateManager()
	handler.history = localHistory(handler)
	handler.drafts = localDrafts(handler)
	handler.study = localStudy(handler)
	handler.semantic = localSemantic()
	handler.search = searchExa
	active, closeActive := connectionHandler(handler)
	server := http.Server{
		Addr:              listenAddr,
		Handler:           active,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      115 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    16 << 10,
	}
	log.Printf("InkBot listening on %s (demo=%t, provider=%s)", listenAddr, *demo, handler.provider())
	err = serve(&server)
	closeActive()
	if err != nil {
		log.Fatal(err)
	}
}

func (b *bridge) close() {
	b.reviews.invalidate()
	b.exports.invalidate()
	b.history.close()
	b.drafts.close()
	b.study.close()
	b.semantic.close()
	b.updates.close()
	b.views.close()
}

// Return normally on systemd stop so any pending attachment is discarded.
func serve(server *http.Server) error {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	go func() {
		<-ctx.Done()
		server.Close()
	}()
	err := server.ListenAndServe()
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

func selectBridge(demo, plan bool, provider string, check, configure bool) (*bridge, error) {
	if (demo && plan) || ((demo || plan) && provider != "") || (check && configure) ||
		((check || configure) && provider == "") {
		return nil, errors.New("select one mode: -demo, -chatgpt, -provider NAME or default Claude; -check-profile or -configure requires -provider")
	}
	if provider != "" {
		if configure {
			return nil, configureProviderProfile(provider)
		}
		if check {
			_, err := loadProviderProfile(provider)
			return nil, err
		}
		profile, err := loadStartupProviderProfile(provider)
		if err != nil {
			return nil, err
		}
		return &bridge{completions: newCompletionsClient(profile), session: randomHex(16), views: newViewServer()}, nil
	}
	if plan {
		return newPlanBridge()
	}
	return newBridge(demo)
}

func newPlanBridge() (*bridge, error) {
	dir, err := configDir()
	if err != nil {
		return nil, err
	}
	client, err := newChatGPTClient(dir)
	if err != nil {
		return nil, err
	}
	return &bridge{plan: client, session: randomHex(16), views: newViewServer()}, nil
}

func newBridge(demo bool) (*bridge, error) {
	if demo {
		return &bridge{demo: true, session: randomHex(16), views: newViewServer()}, nil
	}
	key := strings.TrimSpace(os.Getenv("ANTHROPIC_API_KEY"))
	if key == "" {
		return nil, errors.New("set ANTHROPIC_API_KEY, or use -demo to run offline")
	}
	model := strings.TrimSpace(os.Getenv("ANTHROPIC_MODEL"))
	if model == "" {
		model = "claude-sonnet-4-6"
	}
	return &bridge{api: newClaudeClient(key, model), session: randomHex(16), views: newViewServer()}, nil
}
