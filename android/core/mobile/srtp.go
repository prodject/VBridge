package mobile

import (
	"context"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/turnbind"
	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun"
)

type wireGuardConfig struct {
	uapi, address, dns string
	mtu                int
}

// Convert wg-quick to UAPI without running shell hooks or logging key material.
func parseWireGuard(raw string) (wireGuardConfig, error) {
	c := wireGuardConfig{mtu: 1280}
	invalid := errors.New("Проверьте конфигурацию WireGuard для SRTP: нужны PrivateKey, Address, PublicKey и AllowedIPs")
	if len(raw) > 32768 {
		return c, invalid
	}
	section, peers, private, public, allowed := "", 0, false, false, false
	var lines []string
	key := func(value string) (string, error) {
		b, e := base64.StdEncoding.DecodeString(value)
		if e != nil || len(b) != 32 {
			return "", invalid
		}
		return hex.EncodeToString(b), nil
	}
	for _, line := range strings.Split(raw, "\n") {
		line = strings.TrimSpace(strings.SplitN(line, "#", 2)[0])
		if line == "" {
			continue
		}
		if line == "[Interface]" {
			if section != "" {
				return c, invalid
			}
			section = "interface"
			continue
		}
		if line == "[Peer]" {
			if section == "" || peers > 0 {
				return c, invalid
			}
			section = "peer"
			peers++
			continue
		}
		name, value, ok := strings.Cut(line, "=")
		if !ok {
			return c, invalid
		}
		name, value = strings.TrimSpace(name), strings.TrimSpace(value)
		if section == "interface" {
			switch name {
			case "PrivateKey":
				k, e := key(value)
				if e != nil || private {
					return c, invalid
				}
				private = true
				lines = append(lines, "private_key="+k)
			case "Address":
				if c.address != "" {
					return c, invalid
				}
				c.address = value
			case "DNS":
				c.dns = value
			case "MTU":
				n, e := strconv.Atoi(value)
				if e != nil || n < 1280 || n > 1500 {
					return c, invalid
				}
				c.mtu = n
			case "ListenPort": // The TURN bind owns its transport socket.
			default:
				return c, errors.New("SRTP поддерживает стандартный WireGuard без Amnezia-параметров и скриптов")
			}
		} else if section == "peer" {
			switch name {
			case "PublicKey", "PresharedKey":
				k, e := key(value)
				if e != nil {
					return c, invalid
				}
				field := "preshared_key"
				if name == "PublicKey" {
					if public {
						return c, invalid
					}
					public = true
					field = "public_key"
				}
				lines = append(lines, field+"="+k)
			case "AllowedIPs":
				if !public {
					return c, invalid
				}
				for _, cidr := range strings.Split(value, ",") {
					cidr = strings.TrimSpace(cidr)
					if _, _, e := net.ParseCIDR(cidr); e != nil {
						return c, invalid
					}
					lines = append(lines, "allowed_ip="+cidr)
					allowed = true
				}
			case "PersistentKeepalive":
				n, e := strconv.Atoi(value)
				if e != nil || n < 0 || n > 65535 {
					return c, invalid
				}
				lines = append(lines, "persistent_keepalive_interval="+value)
			case "Endpoint": // Actual WireGuard traffic travels through TURN/SRTP.
			default:
				return c, invalid
			}
		} else {
			return c, invalid
		}
	}
	ip, _, err := net.ParseCIDR(c.address)
	if err != nil || ip.To4() == nil || !private || !public || !allowed || peers != 1 {
		return c, invalid
	}
	// TURNEndpoint ignores this placeholder; the SRTP proxy owns the real peer.
	lines = append(lines, "endpoint=127.0.0.1:1")
	c.uapi = strings.Join(lines, "\n") + "\n"
	return c, nil
}

func (s *Session) runSRTP(hashes []string, workers int) {
	conf, err := parseWireGuard(s.cfg.WGQuickConfig)
	if err != nil {
		s.fail(err)
		return
	}
	link := hashes[0]
	if s.cfg.UseDION {
		link = proxy.DIONAutoLink
	}
	useUDP := true
	if s.cfg.UseUDP != nil {
		useUDP = *s.cfg.UseUDP
	}
	p := proxy.NewProxy(proxy.Config{PeerAddr: net.JoinHostPort(s.cfg.Host, strconv.Itoa(s.cfg.Port)), VKLink: link, UseSrtp: true, UseDTLS: true, UseUDP: useUDP, NumConns: workers, CredPoolCooldown: 120 * time.Second})
	s.mu.Lock()
	s.transport = p
	s.mu.Unlock()
	defer p.Stop()
	cancelStop := context.AfterFunc(s.ctx, func() { p.Stop() })
	defer cancelStop()
	s.log("[SRTP] Preparing call credentials, TURN allocation and DTLS-SRTP handshake")
	boot, cancelBoot := context.WithTimeout(s.ctx, 75*time.Second)
	defer cancelBoot()
	stopBootstrap := context.AfterFunc(boot, func() { p.StopWithTimeout(3 * time.Second) })
	defer stopBootstrap()
	if err = p.Start(); err != nil {
		if boot.Err() == context.DeadlineExceeded {
			s.fail(errors.New("SRTP: TURN/DTLS не подключился за 75 секунд. Подробности в журнале"))
		} else {
			s.fail(fmt.Errorf("SRTP bootstrap: %w", err))
		}
		return
	}
	if err = p.WaitBootstrap(90 * time.Second); err != nil {
		s.fail(errors.New("SRTP не установил соединение с сервером"))
		return
	}
	if !stopBootstrap() || boot.Err() != nil {
		s.fail(errors.New("SRTP: истекло время запуска"))
		return
	}
	cancelBoot()
	data, _ := json.Marshal(map[string]any{"address": conf.address, "dns": conf.dns, "mtu": conf.mtu})
	s.mu.Lock()
	s.provision = string(data)
	s.mu.Unlock()
	s.log("SRTP готов. Подключаем WireGuard")
	select {
	case <-s.ctx.Done():
	case <-p.Done():
		if s.ctx.Err() == nil {
			s.fail(errors.New("SRTP остановлен: проверьте авторизацию звонков и подключитесь заново"))
		}
	}
	s.mu.Lock()
	wg := s.wg
	s.wg = nil
	s.mu.Unlock()
	if wg != nil {
		wg.Close()
	}
}

func (s *Session) attachSRTP(fd int) error {
	conf, err := parseWireGuard(s.cfg.WGQuickConfig)
	if err != nil {
		return err
	}
	dup, err := unix.Dup(fd)
	if err != nil {
		return err
	}
	if err = unix.SetNonblock(dup, true); err != nil {
		unix.Close(dup)
		return err
	}
	t := &androidTUN{file: os.NewFile(uintptr(dup), "vbridge-srtp"), mtu: conf.mtu, events: make(chan tun.Event, 1)}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ctx.Err() != nil || s.transport == nil || s.wg != nil {
		t.Close()
		return errors.New("SRTP не готов")
	}
	wg := device.NewDevice(t, turnbind.NewTURNBind(s.transport), &device.Logger{Verbosef: func(f string, a ...any) { s.log("[WG DEBUG] " + fmt.Sprintf(f, a...)) }, Errorf: func(f string, a ...any) { s.log("[WG ERROR] " + fmt.Sprintf(f, a...)) }})
	if err = wg.IpcSet(conf.uapi); err == nil {
		err = wg.Up()
	}
	if err != nil {
		wg.Close()
		return errors.New("Не удалось применить конфигурацию WireGuard")
	}
	s.wg = wg
	t.events <- tun.EventUp
	return nil
}

type androidTUN struct {
	file   *os.File
	mtu    int
	events chan tun.Event
	once   sync.Once
}

func (t *androidTUN) File() *os.File           { return t.file }
func (t *androidTUN) MTU() (int, error)        { return t.mtu, nil }
func (t *androidTUN) Name() (string, error)    { return "vbridge-srtp", nil }
func (t *androidTUN) Events() <-chan tun.Event { return t.events }
func (t *androidTUN) BatchSize() int           { return 1 }
func (t *androidTUN) Close() error {
	var err error
	t.once.Do(func() { err = t.file.Close(); close(t.events) })
	return err
}
func (t *androidTUN) Read(bufs [][]byte, sizes []int, offset int) (int, error) {
	n, e := t.file.Read(bufs[0][offset:])
	if n > 0 {
		sizes[0] = n
		return 1, e
	}
	return 0, e
}
func (t *androidTUN) Write(bufs [][]byte, offset int) (int, error) {
	for i, b := range bufs {
		if _, e := t.file.Write(b[offset:]); e != nil {
			return i, e
		}
	}
	return len(bufs), nil
}

var _ tun.Device = (*androidTUN)(nil)
