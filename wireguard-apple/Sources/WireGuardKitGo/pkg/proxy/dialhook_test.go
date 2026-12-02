package proxy

import (
	"errors"
	"testing"
)

func TestHelperDialHookCanRefuseBeforeConnect(t *testing.T) {
	refusal := errors.New("route unavailable")
	var calls int
	SetDialHook(func(network, address string) error {
		calls++
		if address != "198.51.100.1:443" {
			t.Fatalf("not resolved: %s", address)
		}
		return refusal
	})
	defer SetDialHook(nil)
	if err := dialControl("tcp4", "198.51.100.1:443", nil); !errors.Is(err, refusal) {
		t.Fatal("TCP hook failure ignored")
	}
	if err := BeforeDialUDP("198.51.100.1:443"); !errors.Is(err, refusal) {
		t.Fatal("UDP hook failure ignored")
	}
	if calls != 2 {
		t.Fatal("a transport bypassed hook")
	}
}
func TestAppWithoutHelperDoesNotPinOrResolve(t *testing.T) {
	SetDialHook(nil)
	if err := BeforeDialUDP("deliberately-not-a-host"); err != nil {
		t.Fatal("nil hook changed app behavior")
	}
	if err := dialControl("tcp4", "198.51.100.1:443", nil); err != nil {
		t.Fatal(err)
	}
}
