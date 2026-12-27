// InkColumn bridges the tablet's local Qt overlay to the Claude Messages API.
package main

import (
	"errors"
	"flag"
	"log"
	"net/http"
	"os"
	"strings"
	"time"
)

const listenAddr = "127.0.0.1:47831"

func main() {
	demo := flag.Bool("demo", false, "test InkColumn offline without a key or Claude requests")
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
	log.Printf("InkColumn listening on %s (demo=%t)", listenAddr, *demo)
	log.Fatal(server.ListenAndServe())
}

func newBridge(demo bool) (*bridge, error) {
	if demo {
		return &bridge{demo: true}, nil
	}
	key := strings.TrimSpace(os.Getenv("ANTHROPIC_API_KEY"))
	if key == "" {
		return nil, errors.New("set ANTHROPIC_API_KEY, or use -demo to run offline")
	}
	model := strings.TrimSpace(os.Getenv("ANTHROPIC_MODEL"))
	if model == "" {
		model = "claude-sonnet-4-6"
	}
	return &bridge{api: newClaudeClient(key, model)}, nil
}
