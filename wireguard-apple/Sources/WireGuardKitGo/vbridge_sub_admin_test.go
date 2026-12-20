package main

import (
	"encoding/json"
	"os/exec"
	"strings"
	"testing"
)

func TestSubscriptionRequestValidation(t *testing.T) {
	for _, action := range []string{"sub.list", "sub.install"} {
		if err := validateSubscriptionRequest(srtpAdminRequest{Action: action}); err != nil {
			t.Fatal(err)
		}
	}
	if validateSubscriptionRequest(srtpAdminRequest{Action: "sub.install", SubPort: 70000}) == nil {
		t.Fatal("invalid port accepted")
	}
	base := srtpAdminRequest{Action: "sub.publish", ServiceID: "existing", Token: strings.Repeat("a", 32), ExpectedRevision: "absent", Payload: json.RawMessage(`{"version":1}`)}
	if err := validateSubscriptionRequest(base); err != nil {
		t.Fatal(err)
	}
	invalid := base
	invalid.Token = "../path"
	if validateSubscriptionRequest(invalid) == nil {
		t.Fatal("unsafe token accepted")
	}
	invalid = base
	invalid.ExpectedRevision = ""
	if validateSubscriptionRequest(invalid) == nil {
		t.Fatal("unguarded write accepted")
	}
	invalid = base
	invalid.Payload = json.RawMessage("not json")
	if validateSubscriptionRequest(invalid) == nil {
		t.Fatal("invalid payload accepted")
	}
	invalid = base
	invalid.Action = "sub.patch"
	if validateSubscriptionRequest(invalid) == nil {
		t.Fatal("missing patch accepted")
	}
}

func TestSubscriptionCommandKeepsPayloadOffCommandLine(t *testing.T) {
	command := subscriptionRemoteCommand("p'ass\nword", "/tmp/.vbridge-sub-test-directory")
	if !strings.Contains(command, "umask 077") || !strings.Contains(command, "cat >") || !strings.Contains(command, "trap ") {
		t.Fatal("missing request isolation or cleanup")
	}
	if err := exec.Command("/bin/bash", "-n", "-c", command).Run(); err != nil {
		t.Fatal("invalid remote shell syntax")
	}
	// The embedded code is static; no subscription token, profile or incoming
	// JSON is passed to the command constructor. Only a random request path.
	if strings.Contains(command, `"expectedRevision":"absent"`) {
		t.Fatal("request data leaked into command")
	}
}
