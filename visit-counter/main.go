// ==============================================================================
//  visit-counter —— 官网访问量计数服务（极简 Go 单二进制）
// ------------------------------------------------------------------------------
//  职责：
//    GET /api/visit  对 Redis 的站点累计计数执行 INCR，返回 {"site": <累计次数>}
//    GET /healthz    探活（同时 PING Redis，Redis 不可用时返回 503）
//  设计：
//    - 不引入任何第三方依赖，内置最小 RESP 客户端（AUTH / SELECT / PING / INCR）
//    - 每次请求新建短连接，低流量场景足够；Redis 数据走已有的 AOF 持久化与备份
//    - 默认复用共享 Redis 的 db 2（admin=db0，spar=db1），键名 yh:visit:site
//  环境变量：
//    LISTEN_ADDR   监听地址，默认 :8080
//    REDIS_HOST    默认 redis（compose 服务名）
//    REDIS_PORT    默认 6379
//    REDIS_PASSWORD 必填（与共享 Redis 的 requirepass 一致）
//    REDIS_DB      默认 2
//    VISIT_KEY     默认 yh:visit:site
// ==============================================================================
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"
)

const (
	defaultListenAddr = ":8080"
	defaultRedisHost  = "redis"
	defaultRedisPort  = "6379"
	defaultRedisDB    = 2
	defaultVisitKey   = "yh:visit:site"
)

type config struct {
	listenAddr string
	redisAddr  string
	redisPass  string
	redisDB    int
	visitKey   string
}

func envOr(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func loadConfig() config {
	db := defaultRedisDB
	if v := strings.TrimSpace(os.Getenv("REDIS_DB")); v != "" {
		if n, err := strconv.Atoi(v); err == nil && n >= 0 && n <= 15 {
			db = n
		}
	}
	return config{
		listenAddr: envOr("LISTEN_ADDR", defaultListenAddr),
		redisAddr:  net.JoinHostPort(envOr("REDIS_HOST", defaultRedisHost), envOr("REDIS_PORT", defaultRedisPort)),
		redisPass:  os.Getenv("REDIS_PASSWORD"),
		redisDB:    db,
		visitKey:   envOr("VISIT_KEY", defaultVisitKey),
	}
}

/* ---------------- 最小 RESP 客户端（只覆盖本服务用到的命令） ---------------- */

func writeCommand(conn net.Conn, args ...string) error {
	var b strings.Builder
	fmt.Fprintf(&b, "*%d\r\n", len(args))
	for _, arg := range args {
		fmt.Fprintf(&b, "$%d\r\n%s\r\n", len(arg), arg)
	}
	_, err := io.WriteString(conn, b.String())
	return err
}

// 读取单行回复：+OK / -ERR ... / :123（本服务不使用批量回复）
func readSimpleReply(r *bufio.Reader) (int64, error) {
	line, err := r.ReadString('\n')
	if err != nil {
		return 0, err
	}
	line = strings.TrimRight(line, "\r\n")
	if line == "" {
		return 0, fmt.Errorf("empty reply")
	}
	switch line[0] {
	case '+':
		return 0, nil
	case '-':
		return 0, fmt.Errorf("redis error: %s", line[1:])
	case ':':
		n, err := strconv.ParseInt(line[1:], 10, 64)
		if err != nil {
			return 0, fmt.Errorf("bad integer reply %q", line)
		}
		return n, nil
	default:
		return 0, fmt.Errorf("unexpected reply %q", line)
	}
}

// 建立连接并完成 AUTH / SELECT，执行回调后关闭连接
func withRedis(cfg config, fn func(conn net.Conn, r *bufio.Reader) error) error {
	conn, err := net.DialTimeout("tcp", cfg.redisAddr, 2*time.Second)
	if err != nil {
		return err
	}
	defer conn.Close()
	_ = conn.SetDeadline(time.Now().Add(3 * time.Second))
	r := bufio.NewReader(conn)
	if cfg.redisPass != "" {
		if err := writeCommand(conn, "AUTH", cfg.redisPass); err != nil {
			return err
		}
		if _, err := readSimpleReply(r); err != nil {
			return fmt.Errorf("auth: %w", err)
		}
	}
	if cfg.redisDB > 0 {
		if err := writeCommand(conn, "SELECT", strconv.Itoa(cfg.redisDB)); err != nil {
			return err
		}
		if _, err := readSimpleReply(r); err != nil {
			return fmt.Errorf("select: %w", err)
		}
	}
	return fn(conn, r)
}

// 站点累计访问量 +1，返回自增后的值
func incrVisit(cfg config) (int64, error) {
	var count int64
	err := withRedis(cfg, func(conn net.Conn, r *bufio.Reader) error {
		if err := writeCommand(conn, "INCR", cfg.visitKey); err != nil {
			return err
		}
		n, err := readSimpleReply(r)
		if err != nil {
			return err
		}
		count = n
		return nil
	})
	return count, err
}

func pingRedis(cfg config) error {
	return withRedis(cfg, func(conn net.Conn, r *bufio.Reader) error {
		if err := writeCommand(conn, "PING"); err != nil {
			return err
		}
		_, err := readSimpleReply(r)
		return err
	})
}

/* ---------------- HTTP ---------------- */

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func newHandler(cfg config) http.Handler {
	mux := http.NewServeMux()

	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		if err := pingRedis(cfg); err != nil {
			log.Printf("healthz: redis unavailable: %v", err)
			http.Error(w, "redis unavailable", http.StatusServiceUnavailable)
			return
		}
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		_, _ = io.WriteString(w, "ok\n")
	})

	mux.HandleFunc("/api/visit", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodGet {
			w.Header().Set("Allow", "GET")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
			return
		}
		count, err := incrVisit(cfg)
		if err != nil {
			log.Printf("visit incr failed: %v", err)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "counter unavailable"})
			return
		}
		writeJSON(w, http.StatusOK, map[string]int64{"site": count})
	})

	return mux
}

func main() {
	cfg := loadConfig()
	log.Printf("visit-counter listening on %s (redis=%s db=%d key=%s)", cfg.listenAddr, cfg.redisAddr, cfg.redisDB, cfg.visitKey)

	srv := &http.Server{
		Addr:              cfg.listenAddr,
		Handler:           newHandler(cfg),
		ReadHeaderTimeout: 3 * time.Second,
		ReadTimeout:       5 * time.Second,
		WriteTimeout:      5 * time.Second,
		IdleTimeout:       30 * time.Second,
	}
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Fatalf("listen failed: %v", err)
	}
}
