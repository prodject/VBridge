//go:build vbridge_helper

package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
)

const helperDIONAuthPath = stateDir + "/dion-authorization.json"

func configureHelperDION(raw string) error {
	var auth proxy.DIONAuthorization
	if json.Unmarshal([]byte(raw), &auth) != nil {
		return proxy.ErrDIONAuthorization
	}
	if data, err := os.ReadFile(helperDIONAuthPath); err == nil {
		var current proxy.DIONAuthorization
		if json.Unmarshal(data, &current) == nil && current.AuthorizationID == auth.AuthorizationID && current.Valid() {
			auth = current
		}
	}
	save := func(next proxy.DIONAuthorization) error {
		if err := os.MkdirAll(filepath.Dir(helperDIONAuthPath), 0700); err != nil {
			return err
		}
		data, err := json.Marshal(next)
		if err != nil {
			return err
		}
		temp, err := os.CreateTemp(filepath.Dir(helperDIONAuthPath), ".dion-auth-*")
		if err != nil {
			return err
		}
		defer os.Remove(temp.Name())
		if _, err = temp.Write(data); err != nil {
			temp.Close()
			return err
		}
		if err = temp.Close(); err != nil {
			return err
		}
		return os.Rename(temp.Name(), helperDIONAuthPath)
	}
	if !auth.Valid() {
		return proxy.ErrDIONAuthorization
	}
	if err := save(auth); err != nil {
		return err
	}
	return proxy.SetDIONAuthorization(auth, save)
}

func (s *helperServer) handleDIONLogout(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodPost || !isLoopbackRemote(r) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	var request struct {
		ID string `json:"authorization_id"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&request) != nil || request.ID == "" {
		http.Error(w, "invalid request", 400)
		return
	}
	s.cancelSetup()
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := os.ReadFile(helperDIONAuthPath)
	var auth proxy.DIONAuthorization
	if err == nil && json.Unmarshal(data, &auth) == nil && auth.AuthorizationID == request.ID {
		s.stopLocked()
		proxy.ClearDIONAuthorization()
		_ = os.Remove(helperDIONAuthPath)
	}
	writeJSON(w, map[string]string{"status": "signed_out"})
}
