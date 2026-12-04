package mobile

import (
	"encoding/base64"
	"encoding/hex"
	"log"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
)

var logDIONSecrets struct {
	sync.RWMutex
	values []string
}

func rememberDIONSecrets(values ...string) {
	logDIONSecrets.Lock()
	defer logDIONSecrets.Unlock()
	logDIONSecrets.values = append(logDIONSecrets.values, values...)
	if len(logDIONSecrets.values) > 32 {
		logDIONSecrets.values = logDIONSecrets.values[len(logDIONSecrets.values)-32:]
	}
}

var sensitiveField = regexp.MustCompile(`(?i)(access_?token|refresh_?token|anonymous_token|anonym_?token|token1?|success_token|password|private_?key|preshared_?key|remixsid6?|authorization)(["']?\s*[:=]\s*["']?)[^\s"',;}&]+`)
var jwtValue = regexp.MustCompile(`[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}`)
var logURL = regexp.MustCompile(`https?://[^\s"'<>]+`)

func (s *Session) redact(message string) string {
	secrets := append([]string{s.cfg.Password, s.cfg.Token, s.cfg.Cookie, s.cfg.WGQuickConfig}, s.cfg.Hashes...)
	logDIONSecrets.RLock()
	secrets = append(secrets, logDIONSecrets.values...)
	logDIONSecrets.RUnlock()
	for _, cookie := range strings.Split(s.cfg.Cookie, ";") {
		if _, v, ok := strings.Cut(strings.TrimSpace(cookie), "="); ok {
			secrets = append(secrets, v)
		}
	}
	for _, line := range strings.Split(s.cfg.WGQuickConfig, "\n") {
		k, v, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		k = strings.TrimSpace(k)
		if k == "PrivateKey" || k == "PresharedKey" {
			v = strings.TrimSpace(v)
			secrets = append(secrets, v)
			if b, e := base64.StdEncoding.DecodeString(v); e == nil {
				secrets = append(secrets, hex.EncodeToString(b))
			}
		}
	}
	for _, secret := range secrets {
		if secret != "" {
			message = strings.ReplaceAll(message, secret, "[скрыто]")
		}
	}
	// Upstream VK error diagnostics can contain whole JSON bodies. Keep the
	// event label without copying arbitrary API payloads into a shared file.
	if i := strings.Index(message, "{"); i >= 0 && (strings.Contains(message, "response:") || strings.Contains(message, "step2 response")) {
		message = message[:i] + "[API body hidden]"
	}
	message = sensitiveField.ReplaceAllString(message, "${1}${2}[скрыто]")
	message = jwtValue.ReplaceAllString(message, "[JWT скрыт]")
	message = logURL.ReplaceAllStringFunc(message, func(value string) string {
		u, e := url.Parse(value)
		if e != nil {
			return "[URL скрыт]"
		}
		u.User = nil
		u.RawQuery = ""
		u.Fragment = ""
		return u.String()
	})
	if len(message) > 4000 {
		message = message[:4000]
	}
	return message
}

type coreLogWriter struct {
	lines   chan string
	dropped atomic.Int64
}

func (w *coreLogWriter) Write(body []byte) (int, error) {
	for _, line := range strings.Split(strings.TrimSpace(string(body)), "\n") {
		if line != "" {
			select {
			case w.lines <- line:
			default:
				w.dropped.Add(1)
			}
		}
	}
	return len(body), nil
}
func (s *Session) installCoreLogging() func() {
	previous, flags, prefix := log.Writer(), log.Flags(), log.Prefix()
	writer := &coreLogWriter{lines: make(chan string, 512)}
	done := make(chan struct{})
	go func() {
		defer close(done)
		for line := range writer.lines {
			s.log("[CORE] " + line)
		}
	}()
	log.SetFlags(0)
	log.SetPrefix("")
	log.SetOutput(writer)
	return func() {
		log.SetOutput(previous)
		log.SetFlags(flags)
		log.SetPrefix(prefix)
		close(writer.lines)
		<-done
		if n := writer.dropped.Load(); n > 0 {
			s.log("[CORE] Log buffer overflow; some diagnostic lines were dropped")
		}
	}
}
