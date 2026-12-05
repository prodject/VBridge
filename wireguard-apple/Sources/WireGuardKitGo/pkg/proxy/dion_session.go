package proxy

import (
	"context"
	"errors"
	"log"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/gorilla/websocket"
)

// DIONCallRotation is a local renewal policy, not a claimed DION service TTL.
const DIONCallRotation = 55 * time.Minute

type dionRoom struct {
	id, slug, token, name string
	created, deadline     time.Time
	ctx                   context.Context
	cancel                context.CancelFunc
	signalMu              sync.Mutex
	signaling             *websocket.Conn
	onSignalLost          func()
}

// DIONSession owns exactly one anonymous call at a time for one VPN connection.
// Workers share its guest identity and call. Credential refresh only reconnects
// signaling; a deadline rotation creates a new identity and call.
type DIONSession struct {
	ctx        context.Context
	cancel     context.CancelFunc
	connector  *dionConnector
	link       string
	maxAge     time.Duration
	onRotate   func()
	onFatal    func(error)
	mu         sync.Mutex
	room       *dionRoom
	creds      *TURNCreds
	nextRelay  uint64
	pending    chan struct{}
	rotation   chan struct{}
	generation uint64
	timer      *time.Timer
	err        error
	terminal   bool
	retryAfter time.Time
}

func NewDIONSession(parent context.Context, link string, onRotate func(), onFatal func(error)) *DIONSession {
	return newDIONSession(parent, link, newDIONConnector(), DIONCallRotation, onRotate, onFatal)
}

func newDIONSession(parent context.Context, link string, c *dionConnector, maxAge time.Duration, onRotate func(), onFatal func(error)) *DIONSession {
	ctx, cancel := context.WithCancel(parent)
	s := &DIONSession{ctx: ctx, cancel: cancel, connector: c, link: link, maxAge: maxAge, onRotate: onRotate, onFatal: onFatal}
	context.AfterFunc(ctx, func() {
		s.mu.Lock()
		if s.timer != nil {
			s.timer.Stop()
		}
		if s.room != nil && s.room.cancel != nil {
			s.room.cancel()
		}
		s.mu.Unlock()
		if c.close != nil {
			c.close()
		}
	})
	go func() {
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				s.CheckDeadline()
			}
		}
	}()
	return s
}

func (s *DIONSession) Close() { s.cancel() }

// CallURL exposes only the share link, never the creator/guest credentials.
func (s *DIONSession) CallURL() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.room == nil {
		return ""
	}
	return s.room.callURL()
}

func (r *dionRoom) callURL() string {
	room := r.slug
	if room == "" {
		room = r.id
	}
	return "https://dion.vc/event/" + url.PathEscape(room)
}

// CheckDeadline also runs on wake/path changes: wall UTC deadlines survive
// process suspension and do not gain extra lifetime from a paused Go timer.
func (s *DIONSession) CheckDeadline() {
	s.mu.Lock()
	r := s.room
	expired := r != nil && !time.Now().UTC().Before(r.deadline)
	s.mu.Unlock()
	if expired {
		s.rotate(r)
	}
}

func (s *DIONSession) rotate(old *dionRoom) {
	s.mu.Lock()
	if s.ctx.Err() != nil || s.room != old || s.rotation != nil || s.terminal {
		s.mu.Unlock()
		return
	}
	done := make(chan struct{})
	s.rotation = done
	s.mu.Unlock()
	log.Printf("DION call: elapsed %s, preparing a new anonymous call", time.Since(old.created).Round(time.Second))
	go func() {
		ctx, cancel := context.WithTimeout(s.ctx, 30*time.Second)
		defer cancel()
		room, err := s.createRoom(ctx)
		var creds *TURNCreds
		if err == nil {
			err = s.initializeRoom(room)
			if err == nil {
				creds, err = s.connectWithRetry(ctx, room)
			}
		}
		s.mu.Lock()
		current := s.ctx.Err() == nil && s.room == old
		if current && err == nil {
			s.room, s.creds = room, creds
			s.err, s.terminal = nil, false
			s.retryAfter = time.Time{}
			s.generation++
			if s.timer != nil {
				s.timer.Stop()
			}
			s.timer = time.AfterFunc(time.Until(room.deadline), func() { s.rotate(room) })
			old.cancel()
		} else if room != nil && room.cancel != nil {
			room.cancel()
		}
		if current && err != nil {
			s.err, s.terminal = err, true
		}
		s.rotation = nil
		close(done)
		s.mu.Unlock()
		if !current || s.ctx.Err() != nil {
			return
		}
		if err != nil {
			log.Printf("DION call: renewal failed; a fresh VPN connection is required: %v", err)
			if s.onFatal != nil {
				s.onFatal(err)
			}
			return
		}
		log.Printf("DION call: new anonymous call ready, reconnecting VPN; next renewal in %s", time.Until(room.deadline).Round(time.Second))
		if s.onRotate != nil {
			s.onRotate()
		}
	}()
}

func (s *DIONSession) createRoom(ctx context.Context) (*dionRoom, error) {
	if s.link == DIONAutoLink {
		return s.connector.createRoom(ctx)
	}
	canonical, err := NormalizeDIONLink(s.link)
	if err != nil {
		return nil, err
	}
	return s.connector.manualRoom(ctx, strings.TrimPrefix(canonical, "dion://"))
}

func (s *DIONSession) initializeRoom(room *dionRoom) error {
	room.created = time.Now().UTC()
	room.deadline = room.created.Add(s.maxAge)
	if expiry, ok := dionJWTExpiry(room.token); ok && expiry.Add(-dionTokenSafetyMargin).Before(room.deadline) {
		room.deadline = expiry.Add(-dionTokenSafetyMargin)
	}
	if !room.created.Before(room.deadline) {
		return errors.New("DION: guest token expired while preparing the call")
	}
	room.ctx, room.cancel = context.WithCancel(s.ctx)
	room.onSignalLost = func() { s.reconnectSignaling(room) }
	log.Printf("Using DION Call, URL Call: %s; next renewal in %s", room.callURL(), time.Until(room.deadline).Round(time.Second))
	return nil
}

func (s *DIONSession) connectWithRetry(ctx context.Context, room *dionRoom) (*TURNCreds, error) {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	stop := context.AfterFunc(room.ctx, cancel)
	defer stop()
	var creds *TURNCreds
	var err error
	for attempt := 0; attempt < 3; attempt++ {
		creds, err = s.connector.connectRoom(ctx, room)
		if err == nil {
			break
		}
		if ctx.Err() != nil {
			return nil, ctx.Err()
		}
		if attempt == 2 {
			break
		}
		timer := time.NewTimer(time.Duration(attempt+1) * 250 * time.Millisecond)
		select {
		case <-ctx.Done():
			timer.Stop()
			return nil, ctx.Err()
		case <-timer.C:
		}
	}
	if err == nil {
		creds.Invalidated = room.ctx.Done()
		if room.deadline.Before(creds.RefreshAfter) {
			creds.RefreshAfter = room.deadline
		}
	}
	return creds, err
}

func (s *DIONSession) reconnectSignaling(room *dionRoom) {
	s.mu.Lock()
	if s.ctx.Err() != nil || s.room != room || s.rotation != nil {
		s.mu.Unlock()
		return
	}
	s.creds = nil
	s.mu.Unlock()
	log.Printf("DION call: signaling lost, reconnecting the existing call")
	go func() {
		ctx, cancel := context.WithTimeout(s.ctx, 30*time.Second)
		defer cancel()
		if _, err := s.Credentials(ctx); err != nil && s.ctx.Err() == nil {
			log.Printf("DION call: signaling recovery failed: %v", err)
			if s.onFatal != nil {
				s.onFatal(err)
			}
		}
	}()
}

func (r *dionRoom) hasSignaling() bool {
	r.signalMu.Lock()
	defer r.signalMu.Unlock()
	return r.signaling != nil
}

func (r *dionRoom) holdSignaling(conn *websocket.Conn) {
	r.signalMu.Lock()
	old := r.signaling
	r.signaling = conn
	r.signalMu.Unlock()
	if old != nil {
		_ = old.Close()
	}
	stop := context.AfterFunc(r.ctx, func() { _ = conn.Close() })
	done := make(chan struct{})
	conn.SetPongHandler(func(string) error { return conn.SetReadDeadline(time.Now().Add(60 * time.Second)) })
	go func() {
		ticker := time.NewTicker(25 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-r.ctx.Done():
				return
			case <-ticker.C:
				if conn.WriteControl(websocket.PingMessage, nil, time.Now().Add(5*time.Second)) != nil {
					_ = conn.Close()
					return
				}
			}
		}
	}()
	go func() {
		defer close(done)
		defer stop()
		defer conn.Close()
		for {
			_ = conn.SetReadDeadline(time.Now().Add(60 * time.Second))
			var frame struct {
				Method string `json:"method"`
			}
			if conn.ReadJSON(&frame) != nil || frame.Method == "server:you_kicked" {
				break
			}
		}
		r.signalMu.Lock()
		current := r.signaling == conn
		if current {
			r.signaling = nil
		}
		r.signalMu.Unlock()
		if current && r.ctx.Err() == nil && r.onSignalLost != nil {
			r.onSignalLost()
		}
	}()
}

func cloneDIONCreds(c *TURNCreds) *TURNCreds {
	if c == nil {
		return nil
	}
	copy := *c
	copy.Addresses = append([]string(nil), c.Addresses...)
	copy.dionEndpoints = nil
	return &copy
}

// Called under s.mu. Round-robin credential sets, not packets: existing
// allocations stay on their relay, while new pool slots use all ICE relays.
func (s *DIONSession) nextCredsLocked() *TURNCreds {
	c := s.creds
	if len(c.dionEndpoints) != 0 {
		c = &c.dionEndpoints[s.nextRelay%uint64(len(c.dionEndpoints))]
		s.nextRelay++
	}
	selected := cloneDIONCreds(c)
	selected.Invalidated = s.creds.Invalidated
	selected.RefreshAfter = s.creds.RefreshAfter
	return selected
}

func (s *DIONSession) Credentials(ctx context.Context) (*TURNCreds, error) {
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		s.CheckDeadline()
		s.mu.Lock()
		if err := s.ctx.Err(); err != nil {
			s.mu.Unlock()
			return nil, err
		}
		if s.terminal {
			err := s.err
			s.mu.Unlock()
			return nil, err
		}
		if s.rotation != nil {
			done := s.rotation
			s.mu.Unlock()
			select {
			case <-ctx.Done():
				return nil, ctx.Err()
			case <-s.ctx.Done():
				return nil, s.ctx.Err()
			case <-done:
			}
			continue
		}
		if s.creds != nil && s.room != nil && s.room.hasSignaling() && !s.creds.IsInvalidated() && time.Now().Before(s.creds.RefreshAfter) {
			c := s.nextCredsLocked()
			s.mu.Unlock()
			return c, nil
		}
		if s.err != nil && time.Now().Before(s.retryAfter) {
			err := s.err
			s.mu.Unlock()
			return nil, err
		}
		if s.pending == nil {
			s.pending = make(chan struct{})
			generation, room, pending := s.generation, s.room, s.pending
			go s.fetch(generation, room, pending)
		}
		pending := s.pending
		s.mu.Unlock()
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-s.ctx.Done():
			return nil, s.ctx.Err()
		case <-pending:
		}
	}
}

func (s *DIONSession) fetch(generation uint64, room *dionRoom, pending chan struct{}) {
	ctx, cancel := context.WithTimeout(s.ctx, 30*time.Second)
	defer cancel()
	var err error
	created := room == nil
	if created {
		room, err = s.createRoom(ctx)
		if err == nil {
			err = s.initializeRoom(room)
		}
		if err == nil {
			s.mu.Lock()
			if s.ctx.Err() != nil || s.generation != generation {
				room.cancel()
				s.mu.Unlock()
				s.finishFetch(generation, nil, context.Canceled, false, pending)
				return
			}
			s.room = room
			s.timer = time.AfterFunc(time.Until(room.deadline), func() { s.rotate(room) })
			s.mu.Unlock()
			log.Printf("DION call: anonymous call created; next renewal in %s", time.Until(room.deadline).Round(time.Second))
		}
	}
	if err != nil {
		// A failed creation request can have succeeded remotely. Stop this
		// VPN attempt instead of issuing a second mutation or changing API.
		s.finishFetch(generation, nil, err, created, pending)
		return
	}
	creds, err := s.connectWithRetry(ctx, room)
	s.finishFetch(generation, creds, err, false, pending)
}

func (s *DIONSession) finishFetch(generation uint64, creds *TURNCreds, err error, terminal bool, pending chan struct{}) {
	s.mu.Lock()
	current := s.generation == generation && s.ctx.Err() == nil
	if current {
		s.creds, s.err, s.terminal = creds, err, terminal
		if err != nil {
			s.retryAfter = time.Now().Add(2 * time.Second)
		}
	}
	if s.pending == pending {
		s.pending = nil
	}
	close(pending)
	s.mu.Unlock()
	if current && terminal && err != nil && !errors.Is(err, context.Canceled) {
		log.Printf("DION call: creation failed; reconnect manually to start a new attempt: %v", err)
		if s.onFatal != nil {
			s.onFatal(err)
		}
	}
}
