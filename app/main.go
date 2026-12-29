// Command booking is the course app: a tiny ferry booking service with no dependencies.
// You never need to change it. Each lesson uses one of its behaviours:
//
//	GET  /            who answered, which version, and the configured greeting
//	GET  /bookings    list bookings        POST /bookings?name=Ana  add one
//	GET  /healthz     liveness             GET  /readyz             readiness
//	GET  /metrics     Prometheus metrics   GET  /work?ms=200        burn CPU
//	POST /admin/ready?value=false          stop being ready
//	POST /admin/hang                       stop answering liveness checks
//
// Run as "booking worker" it processes one batch and exits, for the Job lessons.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

var version = "dev"

type booking struct {
	Name string    `json:"name"`
	At   time.Time `json:"at"`
}

// store keeps bookings in memory, and also in a file when DATA_DIR is set.
type store struct {
	mu    sync.Mutex
	path  string
	items []booking
}

func openStore(dir string) (*store, error) {
	s := &store{items: []booking{}}
	if dir == "" {
		return s, nil
	}
	s.path = filepath.Join(dir, "bookings.jsonl")
	file, err := os.Open(s.path)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	defer file.Close()
	lines := bufio.NewScanner(file)
	for lines.Scan() {
		var b booking
		if err := json.Unmarshal(lines.Bytes(), &b); err != nil {
			return nil, fmt.Errorf("read %s: %w", s.path, err)
		}
		s.items = append(s.items, b)
	}
	return s, lines.Err()
}

func (s *store) add(name string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	b := booking{Name: name, At: time.Now().UTC()}
	if s.path != "" {
		file, err := os.OpenFile(s.path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		if err != nil {
			return err
		}
		defer file.Close()
		if err := json.NewEncoder(file).Encode(b); err != nil {
			return err
		}
	}
	s.items = append(s.items, b)
	return nil
}

func (s *store) list() []booking {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]booking{}, s.items...)
}

func env(name, fallback string) string {
	if value, ok := os.LookupEnv(name); ok {
		return value
	}
	return fallback
}

func seconds(name string) time.Duration {
	value, err := strconv.Atoi(env(name, "0"))
	if err != nil {
		slog.Error("not a number of seconds", "variable", name, "value", os.Getenv(name))
		os.Exit(1)
	}
	return time.Duration(value) * time.Second
}

func burn(d time.Duration) {
	for end := time.Now().Add(d); time.Now().Before(end); {
	}
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(value)
}

func worker() {
	batch := env("BATCH", "0")
	slog.Info("batch started", "batch", batch)
	time.Sleep(seconds("WORK_SECONDS"))
	if env("FAIL", "false") == "true" {
		slog.Error("batch failed", "batch", batch)
		os.Exit(1)
	}
	slog.Info("batch finished", "batch", batch)
}

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))
	if len(os.Args) > 1 && os.Args[1] == "worker" {
		worker()
		return
	}

	host, _ := os.Hostname()
	bookings, err := openStore(env("DATA_DIR", ""))
	if err != nil {
		slog.Error("cannot open the store", "error", err.Error())
		os.Exit(1)
	}
	var ready, hung atomic.Bool
	var requests atomic.Int64

	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{
			"app": "booking", "version": version, "pod": host, "greeting": env("GREETING", "Welcome aboard"),
		})
	})
	mux.HandleFunc("GET /bookings", func(w http.ResponseWriter, r *http.Request) {
		writeJSON(w, http.StatusOK, bookings.list())
	})
	mux.HandleFunc("POST /bookings", func(w http.ResponseWriter, r *http.Request) {
		name := strings.TrimSpace(r.URL.Query().Get("name"))
		if name == "" || len(name) > 100 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "name must have 1 to 100 characters"})
			return
		}
		if err := bookings.add(name); err != nil {
			slog.Error("cannot save the booking", "error", err.Error())
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "booking not saved"})
			return
		}
		writeJSON(w, http.StatusCreated, map[string]string{"booked": name, "pod": host})
	})
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, r *http.Request) {
		if hung.Load() {
			select {
			case <-r.Context().Done():
			case <-time.After(time.Minute):
			}
			return
		}
		fmt.Fprintln(w, "ok")
	})
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, r *http.Request) {
		if !ready.Load() {
			http.Error(w, "not ready", http.StatusServiceUnavailable)
			return
		}
		fmt.Fprintln(w, "ready")
	})
	mux.HandleFunc("GET /metrics", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/plain; version=0.0.4")
		fmt.Fprintf(w, "# HELP booking_requests_total Requests handled.\n# TYPE booking_requests_total counter\nbooking_requests_total{version=%q} %d\n", version, requests.Load())
		fmt.Fprintf(w, "# HELP booking_bookings Bookings held.\n# TYPE booking_bookings gauge\nbooking_bookings %d\n", len(bookings.list()))
	})
	mux.HandleFunc("GET /work", func(w http.ResponseWriter, r *http.Request) {
		ms, err := strconv.Atoi(r.URL.Query().Get("ms"))
		if err != nil || ms < 0 || ms > 10_000 {
			writeJSON(w, http.StatusBadRequest, map[string]string{"error": "ms must be 0 to 10000"})
			return
		}
		burn(time.Duration(ms) * time.Millisecond)
		writeJSON(w, http.StatusOK, map[string]any{"worked_ms": ms, "pod": host})
	})
	mux.HandleFunc("POST /admin/ready", func(w http.ResponseWriter, r *http.Request) {
		ready.Store(r.URL.Query().Get("value") != "false")
		slog.Info("readiness changed", "ready", ready.Load())
	})
	mux.HandleFunc("POST /admin/hang", func(w http.ResponseWriter, r *http.Request) {
		hung.Store(true)
		slog.Warn("liveness checks will now hang")
	})

	server := &http.Server{
		Addr:              ":" + env("PORT", "8080"),
		ReadHeaderTimeout: 5 * time.Second,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			requests.Add(1)
			mux.ServeHTTP(w, r)
		}),
	}

	stop, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer cancel()
	go func() {
		time.Sleep(seconds("STARTUP_SECONDS"))
		ready.Store(true)
		slog.Info("ready", "version", version, "pod", host)
	}()
	go func() {
		if err := server.ListenAndServe(); !errors.Is(err, http.ErrServerClosed) {
			slog.Error("server stopped", "error", err.Error())
			os.Exit(1)
		}
	}()
	slog.Info("listening", "address", server.Addr, "version", version)

	<-stop.Done()
	slog.Info("asked to stop, finishing open requests")
	ready.Store(false)
	finish, cancelFinish := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancelFinish()
	if err := server.Shutdown(finish); err != nil {
		slog.Error("did not finish in time", "error", err.Error())
		os.Exit(1)
	}
	slog.Info("stopped cleanly")
}
