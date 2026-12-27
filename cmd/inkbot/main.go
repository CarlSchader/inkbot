// InkBot bridges the tablet's local Qt overlay to the Claude Messages API.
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
	demo := flag.Bool("demo", false, "test InkBot offline without a key or Claude requests")
	flag.Parse()
	if flag.NArg() != 0 {
		log.Fatal("unexpected arguments; use -help for usage")
	}
	handler, err := newBridge(*demo)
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
	log.Printf("InkBot listening on %s (demo=%t)", listenAddr, *demo)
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

func newBridge(demo bool) (*bridge, error) {
	if demo {
		return &bridge{demo: true, views: newViewServer()}, nil
	}
	key := strings.TrimSpace(os.Getenv("ANTHROPIC_API_KEY"))
	if key == "" {
		return nil, errors.New("set ANTHROPIC_API_KEY, or use -demo to run offline")
	}
	model := strings.TrimSpace(os.Getenv("ANTHROPIC_MODEL"))
	if model == "" {
		model = "claude-sonnet-4-6"
	}
	return &bridge{api: newClaudeClient(key, model), views: newViewServer()}, nil
}
