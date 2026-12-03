package proxy

import (
	"errors"
	"strings"
	"testing"
	"time"
)

func TestBootstrapErrorSurvivesCancellationAndRedactsSecrets(t *testing.T) {
	SetVKCookieAuth(true, "remixsid=private-cookie", []string{"abcdefghijklmnop"})
	defer SetVKCookieAuth(false, "", nil)
	p := NewProxy(Config{VKLink: "abcdefghijklmnop", WrapAPassword: "private-password"})
	defer p.Stop()
	if p.BootstrapErrorText() != "" {
		t.Fatal("unstarted runtime has an error")
	}
	p.signalBootstrapDone(errors.New("SRTP setup failed: private-password remixsid=private-cookie"))
	p.cancel()
	p.signalBootstrapDone(errors.New("context canceled"))
	message := p.BootstrapErrorText()
	if !strings.Contains(message, "SRTP setup failed") || strings.Contains(message, "private-") {
		t.Fatalf("root cause lost or secret exposed: %s", message)
	}
	for i := 0; i < 2; i++ {
		if p.BootstrapErrorText() != message {
			t.Fatal("diagnostic read consumed fatal error")
		}
	}
}

func TestBootstrapSuccessDoesNotBecomeShutdownError(t *testing.T) {
	p := NewProxy(Config{UseSrtp: true})
	defer p.Stop()
	p.credPool.fetch = func(bool) (string, *TURNCreds, error) {
		return "", nil, errors.New("test TURN allocation failed")
	}
	if err := p.runConnection(p.ctx, "unused", make(chan struct{}, 1), 0); err == nil {
		t.Fatal("failed bootstrap attempt unexpectedly succeeded")
	}
	if !strings.Contains(p.BootstrapErrorText(), "test TURN allocation failed") {
		t.Fatal("in-progress bootstrap discarded its last attempt's cause")
	}
	p.signalBootstrapDone(nil)
	if err := p.WaitBootstrap(time.Second); err != nil {
		t.Fatal(err)
	}
	p.signalBootstrapDone(errors.New("later shutdown"))
	if p.BootstrapErrorText() != "" {
		t.Fatal("successful bootstrap replaced with later error")
	}
}
