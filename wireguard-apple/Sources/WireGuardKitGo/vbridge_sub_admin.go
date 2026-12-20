package main

import (
	"crypto/rand"
	_ "embed"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"regexp"
	"time"

	"golang.org/x/crypto/ssh"
)

//go:embed vbridge_sub_server.py
var subscriptionServerCode string

//go:embed vbridge_sub_admin.py
var subscriptionAdminCode string

type subscriptionRecord struct {
	Token       string `json:"token"`
	URL         string `json:"url"`
	Revision    string `json:"revision"`
	PayloadJSON string `json:"payloadJSON"`
}

type subscriptionInstallation struct {
	ServiceID     string               `json:"serviceID"`
	Managed       bool                 `json:"managed"`
	Active        bool                 `json:"active"`
	Port          int                  `json:"port"`
	Subscriptions []subscriptionRecord `json:"subscriptions"`
}

type subscriptionAdminResponse struct {
	OK            bool                       `json:"ok"`
	Message       string                     `json:"message"`
	Code          string                     `json:"code,omitempty"`
	CommitStatus  string                     `json:"commitStatus,omitempty"`
	Installations []subscriptionInstallation `json:"installations,omitempty"`
	Subscription  *subscriptionRecord        `json:"subscription,omitempty"`
}

var subscriptionTokenPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{8,128}$`)

func validateSubscriptionRequest(req srtpAdminRequest) error {
	switch req.Action {
	case "sub.list":
		return nil
	case "sub.install":
		if req.SubPort != 0 && !catalogPort(req.SubPort) {
			return fmt.Errorf("Invalid subscription port")
		}
		return nil
	case "sub.publish", "sub.patch", "sub.delete":
		if !subscriptionTokenPattern.MatchString(req.Token) || req.ServiceID == "" || req.ExpectedRevision == "" {
			return fmt.Errorf("Reload the subscription before saving")
		}
		if req.Action == "sub.publish" && (!json.Valid(req.Payload) || len(req.Payload) > 4*1024*1024) {
			return fmt.Errorf("Invalid subscription payload")
		}
		if req.Action == "sub.patch" && (!json.Valid(req.Patch) || len(req.Patch) > 256*1024) {
			return fmt.Errorf("Invalid subscription edit")
		}
		return nil
	}
	return fmt.Errorf("Unsupported subscription action")
}

func subscriptionRemoteCommand(password, requestDirectory string) string {
	// Payload is sent over SSH stdin into a private, unpredictable directory,
	// not interpolated into shell arguments or logged. sudo can consume its own
	// password on stdin without consuming the request file.
	requestPath := requestDirectory + "/request.json"
	execute := "python3 -c " + shellQuoteDeploy(subscriptionAdminCode) + " " + shellQuoteDeploy(requestPath)
	return "set -e; umask 077; mkdir -- " + shellQuoteDeploy(requestDirectory) + "; " +
		"trap " + shellQuoteDeploy("rm -f -- "+shellQuoteDeploy(requestPath)+"; rmdir -- "+shellQuoteDeploy(requestDirectory)) + " EXIT HUP INT TERM; " +
		"cat > " + shellQuoteDeploy(requestPath) + "; " + rootDeployCommand(execute, password)
}

func runSubscriptionAdmin(client *ssh.Client, req srtpAdminRequest) srtpAdminResponse {
	request := map[string]any{"action": req.Action, "host": req.Host, "serviceID": req.ServiceID, "token": req.Token,
		"expectedRevision": req.ExpectedRevision, "serverCode": base64.StdEncoding.EncodeToString([]byte(subscriptionServerCode))}
	if req.SubPort != 0 {
		request["subPort"] = req.SubPort
	}
	if len(req.Payload) > 0 {
		request["payload"] = req.Payload
	}
	if len(req.Patch) > 0 {
		request["patch"] = req.Patch
	}
	data, err := json.Marshal(request)
	if err != nil {
		return srtpAdminResponse{Message: "Unable to encode subscription request"}
	}
	random := make([]byte, 16)
	if _, err = rand.Read(random); err != nil {
		return srtpAdminResponse{Message: "Unable to prepare a secure subscription request"}
	}
	directory := "/tmp/.vbridge-sub-" + hex.EncodeToString(random)
	stdout, _, err := runSSHCommandSeparatedWithInput(client, subscriptionRemoteCommand(req.Password, directory), data, 100*time.Second)
	var result subscriptionAdminResponse
	if err != nil || len(stdout) > 12*1024*1024 || json.Unmarshal([]byte(stdout), &result) != nil {
		result = subscriptionAdminResponse{Message: "Unable to verify the server response; reload subscriptions before retrying", Code: "unknown_outcome", CommitStatus: "unknown"}
	}
	return srtpAdminResponse{OK: result.OK, Message: result.Message, SubscriptionAdmin: &result}
}
