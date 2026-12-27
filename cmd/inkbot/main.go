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
	if len(os.Args) == 2 {
		switch os.Args[1] {
		case "chatgpt-login", "chatgpt-status", "chatgpt-logout":
			if err := runPlanCommand(os.Args[1]); err != nil {
				log.Fatal(err)
			}
			return
		}
	}
	demo := flag.Bool("demo", false, "test InkBot offline without any provider requests")
	plan := flag.Bool("chatgpt", false, "use the ChatGPT plan authorized via inkbot chatgpt-login (no API key)")
	flag.Parse()
	if flag.NArg() != 0 || (*demo && *plan) {
		log.Fatal("select one mode: -demo, -chatgpt or default Claude; account commands: chatgpt-login, chatgpt-status, chatgpt-logout")
	}
	var handler *bridge
	var err error
	if *plan {
		handler, err = newPlanBridge()
	} else {
		handler, err = newBridge(*demo)
	}
	if err != nil {
		log.Fatal(err)
	}
	server := http.Server{
		Addr:              listenAddr,
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       15 * time.Second,
		WriteTimeout:      115 * time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    16 << 10,
	}
	log.Printf("InkBot listening on %s (demo=%t, provider=%s)", listenAddr, *demo, handler.provider())
	err = serve(&server)
	handler.views.close()
	if err != nil {
		log.Fatal(err)
	}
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
