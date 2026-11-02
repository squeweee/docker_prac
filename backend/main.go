package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"time"

	_ "github.com/lib/pq"
)

type Item struct {
	ID   int    `json:"id"`
	Name string `json:"name"`
}

func env(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func main() {
	// URL корректно экранирует специальные символы в учётных данных.
	dsn := &url.URL{Scheme: "postgres", Host: net.JoinHostPort(env("DB_HOST", "db"), env("DB_PORT", "5432")), Path: "/" + env("DB_NAME", "appdb"), User: url.UserPassword(env("DB_USER", "app"), os.Getenv("DB_PASSWORD"))}
	query := dsn.Query()
	query.Set("sslmode", env("DB_SSLMODE", "disable"))
	query.Set("connect_timeout", "5")
	dsn.RawQuery = query.Encode()
	db, err := sql.Open("postgres", dsn.String())
	if err != nil {
		log.Fatal("database configuration failed")
	}
	defer db.Close()
	db.SetMaxOpenConns(5)
	db.SetMaxIdleConns(2)
	db.SetConnMaxLifetime(5 * time.Minute)
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	err = db.PingContext(ctx)
	cancel()
	if err != nil {
		log.Fatal("database unavailable at startup")
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/api/items", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", "GET")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
		defer cancel()
		rows, err := db.QueryContext(ctx, "SELECT id, name FROM items ORDER BY id")
		if err != nil {
			http.Error(w, "database query failed", http.StatusServiceUnavailable)
			return
		}
		defer rows.Close()
		items := []Item{}
		for rows.Next() {
			var item Item
			if err := rows.Scan(&item.ID, &item.Name); err != nil {
				http.Error(w, "database read failed", 500)
				return
			}
			items = append(items, item)
		}
		if err := rows.Err(); err != nil {
			http.Error(w, "database read failed", 500)
			return
		}
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		if err := json.NewEncoder(w).Encode(items); err != nil {
			log.Print("response write failed")
		}
	})
	// FileServer сам отдаёт index.html для / без перенаправления на /index.html.
	mux.Handle("/", http.FileServer(http.Dir(env("STATIC_DIR", "/app/static"))))
	server := &http.Server{Addr: ":" + env("HTTP_PORT", "8080"), Handler: mux, ReadHeaderTimeout: 5 * time.Second, ReadTimeout: 10 * time.Second, WriteTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second}
	log.Printf("database ready; listening on %s", server.Addr)
	log.Fatal(server.ListenAndServe())
}
