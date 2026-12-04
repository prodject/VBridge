// SPDX-License-Identifier: GPL-3.0-only
package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/csqtt25"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/device"
)

// Observer is implemented by Android's VpnService. The app itself is excluded
// from the VPN so VK bootstrap/DNS sockets also use the physical network.
type Observer interface {
	Protect(fd int) bool
	OnLog(message string)
}

type Session struct {
	ctx       context.Context
	cancel    context.CancelFunc
	cfg       profile
	observer  Observer
	mu        sync.Mutex
	target    int
	transport *proxy.Proxy
	wg        *device.Device
	engine    *csqtt25.Client
	tun       *os.File
	provision string
	failure   string
	down      chan []byte
	done      chan struct{}
	pool      *credentialPool
	dion      *proxy.DIONSession
	peer      *net.UDPAddr
	stopOnce  sync.Once
}

var sessions struct {
	sync.Mutex
	active *Session
}

// NewSession returns immediately; Provision becomes available after bootstrap.
func NewSession(configuration string, observer Observer) (*Session, error) {
	if observer == nil {
		return nil, errors.New("VPN service is unavailable")
	}
	var cfg profile
	if len(configuration) > 65536 || json.Unmarshal([]byte(configuration), &cfg) != nil {
		return nil, invalidProfile()
	}
	if err := cfg.validate(); err != nil {
		return nil, err
	}
	if controls(cfg.Cookie) || len(cfg.Cookie) > 16384 {
		return nil, errors.New("Некорректная сессия VK")
	}
	sessions.Lock()
	defer sessions.Unlock()
	if sessions.active != nil {
		return nil, errors.New("Предыдущее подключение ещё завершается")
	}
	ctx, cancel := context.WithCancel(context.Background())
	s := &Session{ctx: ctx, cancel: cancel, cfg: cfg, observer: observer, down: make(chan []byte, 256), done: make(chan struct{})}
	sessions.active = s
	go s.run()
	return s, nil
}

func (s *Session) run() {
	defer close(s.done)
	defer func() {
		sessions.Lock()
		if sessions.active == s {
			sessions.active = nil
		}
		sessions.Unlock()
	}()
	defer s.cancel()
	restoreLogs := s.installCoreLogging()
	defer restoreLogs()
	proxy.SetSocketControlHook(s.control)
	defer proxy.SetSocketControlHook(nil)
	s.log(fmt.Sprintf("[APP] Starting mode=%s peer=%s workers=%d provider=%s", s.cfg.Mode, net.JoinHostPort(s.cfg.Host, fmt.Sprint(s.cfg.Port)), s.cfg.Workers, map[bool]string{true: "DION", false: "VK"}[s.cfg.UseDION]))
	boot, cancel := context.WithTimeout(s.ctx, 90*time.Second)
	defer cancel()
	hashes := s.cfg.Hashes
	if !s.cfg.UseDION && s.cfg.Token != "" {
		s.log("Создаём звонок VK")
		hash, err := createCall(boot, s.cfg.Token)
		if err != nil {
			s.fail(err)
			return
		}
		hashes = []string{hash}
	}
	if s.cfg.UseDION {
		hashes = []string{proxy.DIONAutoLink}
	}
	if len(hashes) == 0 {
		s.fail(errors.New("У клиента нет звонка VK. Добавьте ссылку на звонок в настройках клиента"))
		return
	}
	links := make([]string, len(hashes))
	for i, h := range hashes {
		links[i] = "https://vk.ru/call/join/" + h
	}
	proxy.SetVKCookieAuth(!s.cfg.UseDION && s.cfg.Cookie != "", s.cfg.Cookie, links)
	workers := s.cfg.Workers
	if !s.cfg.UseDION && s.cfg.Cookie != "" {
		workers = proxy.VKAccountWorkerLimit(workers)
	}
	s.mu.Lock()
	s.target = workers
	s.mu.Unlock()
	if s.cfg.Mode == "srtp" {
		s.runSRTP(hashes, workers)
		return
	}
	s.log("Получаем доступ к TURN")
	peer, err := net.ResolveUDPAddr("udp", net.JoinHostPort(s.cfg.Host, fmt.Sprint(s.cfg.Port)))
	if err != nil {
		s.fail(errors.New("Не удалось определить адрес сервера"))
		return
	}
	s.peer = peer
	if s.cfg.UseDION {
		s.mu.Lock()
		s.dion = proxy.NewDIONSession(s.ctx, proxy.DIONAutoLink, func() {
			s.pool.invalidate()
			s.PathChanged()
		}, s.fail)
		s.mu.Unlock()
	}
	s.pool = &credentialPool{fetch: func(ctx context.Context, worker int) (*proxy.TURNCreds, error) {
		if s.cfg.UseDION {
			return s.dion.Credentials(ctx)
		}
		if s.cfg.Cookie != "" {
			return proxy.VKCookieCredForSlot(ctx, 0, "", "", s.pool.held())
		}
		type answer struct {
			cred *proxy.TURNCreds
			err  error
		}
		result := make(chan answer, 1)
		go func() {
			c, e := proxy.GetVKCreds(hashes[(worker-1)%len(hashes)], nil, "", "", 0, 0, "", "")
			result <- answer{c, e}
		}()
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case a := <-result:
			return a.cred, a.err
		}
	}}
	// The first allocation obtains VK credentials before Android installs TUN.
	engine, err := csqtt25.Dial(boot, csqtt25.ClientConfig{
		Password: s.cfg.Password, Workers: workers, Mode: csqtt25.ModeUnified, Keys: csqtt25.KeysAuto,
		Dial: s.dialRelay, Deliver: func(packet []byte) {
			select {
			case s.down <- packet:
			default:
			}
		},
		WriteBound: csqtt25.DefaultWriteBound, WakeWindow: 10 * time.Second,
		Logf: func(format string, args ...any) {
			if strings.Contains(format, "configuration:") || strings.Contains(format, "agrees to") {
				s.log(fmt.Sprintf(format, args...))
			}
		},
	})
	if err != nil {
		s.fail(err)
		return
	}
	defer engine.Close()
	s.mu.Lock()
	s.engine = engine
	conf := engine.Config()
	data, _ := json.Marshal(map[string]any{"address": conf.TunnelIP, "dns": conf.DNS, "mtu": 1400})
	s.provision = string(data)
	s.mu.Unlock()
	s.log("Сервер готов. Подключаем VPN")
	select {
	case <-s.ctx.Done():
	case <-engine.Done():
		if err := engine.Err(); err != nil {
			s.fail(err)
		}
	}
	s.mu.Lock()
	file := s.tun
	s.tun = nil
	s.mu.Unlock()
	if file != nil {
		_ = file.Close()
	}
}

func (s *Session) Provision() string { s.mu.Lock(); defer s.mu.Unlock(); return s.provision }
func (s *Session) Error() string {
	s.mu.Lock()
	ready := s.transport != nil || s.engine != nil
	s.mu.Unlock()
	if ready && !s.cfg.UseDION && proxy.VKCookieAuthError() != "" {
		s.fail(proxy.ErrVKCookieRejected)
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.failure
}
func (s *Session) Stats() string {
	s.mu.Lock()
	e, transport, dion, target := s.engine, s.transport, s.dion, s.target
	s.mu.Unlock()
	values := map[string]any{"up": int64(0), "down": int64(0), "workers": 0, "target": s.cfg.Workers}
	if target > 0 {
		values["target"] = target
	}
	if e != nil {
		st := e.Stats()
		values["up"] = st.TxBytes
		values["down"] = st.RxBytes
		values["workers"] = st.Live
		values["target"] = st.Target
	}
	if transport != nil {
		st := transport.GetStats()
		values["up"], values["down"], values["workers"] = st.TxBytes, st.RxBytes, st.ActiveConns
		values["call_url"] = st.CallURL
	} else if dion != nil {
		values["call_url"] = dion.CallURL()
	}
	data, _ := json.Marshal(values)
	return string(data)
}
func (s *Session) PathChanged() {
	s.mu.Lock()
	e, dion, transport := s.engine, s.dion, s.transport
	s.mu.Unlock()
	if dion != nil {
		dion.CheckDeadline()
	}
	if transport != nil {
		transport.OnPathChange()
	}
	if e != nil {
		e.OnPathChange()
	}
}
func (s *Session) Stop() { s.stopOnce.Do(s.cancel); <-s.done }
func (s *Session) fail(err error) {
	if s.ctx.Err() != nil {
		return
	}
	message := err.Error()
	var captcha *proxy.CaptchaRequiredError
	var unavailable *proxy.CallUnavailableError
	if errors.As(err, &captcha) {
		message = "VK запросил капчу. Войдите в VK в настройках Connector и повторите подключение"
	}
	if errors.As(err, &unavailable) {
		message = fmt.Sprintf("VK отклонил звонок (код %d). Войдите в VK или обновите ссылку клиента", unavailable.Code)
	}
	message = s.redact(message)
	s.mu.Lock()
	s.failure = message
	s.mu.Unlock()
	s.log(message)
	s.cancel()
}
func (s *Session) log(message string) { s.observer.OnLog(s.redact(message)) }

// Android supplies raw IP packets, without Apple's four-byte address-family
// header. Never use Darwin's NativeTun or privileged interface ioctls here.
func (s *Session) Attach(fd int) error {
	if s.cfg.Mode == "srtp" {
		return s.attachSRTP(fd)
	}
	dup, err := unix.Dup(fd)
	if err != nil {
		return err
	}
	if err = unix.SetNonblock(dup, true); err != nil {
		unix.Close(dup)
		return err
	}
	file := os.NewFile(uintptr(dup), "vbridge-tun")
	s.mu.Lock()
	if s.ctx.Err() != nil || s.engine == nil || s.tun != nil {
		s.mu.Unlock()
		file.Close()
		return errors.New("Туннель не готов")
	}
	s.tun = file
	e := s.engine
	s.mu.Unlock()
	go func() {
		buffer := make([]byte, 65535)
		for {
			n, err := file.Read(buffer)
			if err != nil {
				if s.ctx.Err() == nil {
					s.fail(errors.New("Не удалось прочитать VPN-интерфейс"))
				}
				return
			}
			if n > 0 {
				_ = e.Send(buffer[:n])
			}
		}
	}()
	go func() {
		for {
			select {
			case <-s.ctx.Done():
				return
			case packet := <-s.down:
				if _, err := file.Write(packet); err != nil {
					if s.ctx.Err() == nil {
						s.fail(errors.New("Не удалось записать VPN-пакет"))
					}
					return
				}
			}
		}
	}()
	return nil
}

func createCall(ctx context.Context, token string) (string, error) {
	client := &http.Client{Timeout: 20 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	form := url.Values{"v": {"5.276"}, "access_token": {token}}
	req, _ := http.NewRequestWithContext(ctx, "POST", "https://api.vk.ru/method/calls.start", strings.NewReader(form.Encode()))
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	response, err := client.Do(req)
	if err != nil {
		return "", errors.New("Не удалось связаться с VK")
	}
	defer response.Body.Close()
	var body struct {
		Response struct {
			Link string `json:"join_link"`
		} `json:"response"`
		Error struct {
			Code int `json:"error_code"`
		} `json:"error"`
	}
	if response.StatusCode != 200 || json.NewDecoder(io.LimitReader(response.Body, 512*1024)).Decode(&body) != nil {
		return "", errors.New("VK вернул некорректный ответ")
	}
	if body.Error.Code != 0 {
		return "", fmt.Errorf("VK отклонил токен клиента (код %d). Обновите ссылку у владельца сервера", body.Error.Code)
	}
	u, e := url.Parse(body.Response.Link)
	if e != nil || u.Scheme != "https" || (u.Host != "vk.ru" && u.Host != "vk.com") || !strings.HasPrefix(u.Path, "/call/join/") {
		return "", errors.New("VK не вернул ссылку на звонок")
	}
	return strings.TrimPrefix(u.Path, "/call/join/"), nil
}

func (s *Session) control(_ string, _ string, raw syscall.RawConn) error {
	var refused bool
	if err := raw.Control(func(fd uintptr) { refused = !s.observer.Protect(int(fd)) }); err != nil {
		return err
	}
	if refused {
		return errors.New("Не удалось исключить транспортный сокет из VPN")
	}
	return nil
}
