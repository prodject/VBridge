//go:build vbridge_helper

package main

import (
	"context"
	"fmt"
	"log"
	"net"
	"os/exec"
	"strings"
	"time"
)

// The standalone macOS helper outlives the app, so observe its physical
// default route here rather than relying on foreground Swift callbacks.
func monitorCSQTTNetwork(r *csqttRuntime, tunName, relayIP string) func() {
	ctx, cancel := context.WithCancel(r.ctx)
	done := make(chan struct{})
	go func() {
		defer close(done)
		lastPath, _ := csqttPhysicalPath(ctx)
		lastTick := time.Now()
		ticker := time.NewTicker(2 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
			now := time.Now()
			if now.Sub(lastTick) > 5*time.Second {
				r.WakeHealthCheck()
			}
			lastTick = now
			path, err := csqttPhysicalPath(ctx)
			if err != nil {
				continue
			} // no physical route yet; wait for recovery
			if path == lastPath {
				continue
			}
			// Restore the relay's bypass route before starting allocations on
			// the new path, so they cannot recurse into our own /1 routes.
			nextGateway := strings.SplitN(path, "|", 2)[0]
			commandCtx, end := context.WithTimeout(ctx, 3*time.Second)
			output, err := exec.CommandContext(commandCtx, "route", "change", "-host", relayIP, nextGateway).CombinedOutput()
			end()
			if err != nil {
				log.Printf("csqtt 2.5: relay route recovery: %v: %s", err, strings.TrimSpace(string(output)))
				continue
			}
			writeRouteState(tunName, relayIP, nextGateway)
			lastPath = path
			r.OnPathChange()
		}
	}()
	return func() { cancel(); <-done }
}

// Include the interface's addresses: changing Wi-Fi networks can retain the
// same gateway address while invalidating every previous TURN allocation.
func csqttPhysicalPath(ctx context.Context) (string, error) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "route", "-n", "get", "default").Output()
	if err != nil {
		return "", err
	}
	gateway, iface := "", ""
	for _, line := range strings.Split(string(out), "\n") {
		parts := strings.Fields(line)
		if len(parts) < 2 {
			continue
		}
		switch parts[0] {
		case "gateway:":
			gateway = parts[1]
		case "interface:":
			iface = parts[1]
		}
	}
	if gateway == "" || iface == "" || strings.HasPrefix(iface, "utun") {
		return "", fmt.Errorf("no physical default route")
	}
	device, err := net.InterfaceByName(iface)
	if err != nil {
		return "", err
	}
	addresses, err := device.Addrs()
	if err != nil {
		return "", err
	}
	var list []string
	for _, address := range addresses {
		list = append(list, address.String())
	}
	return gateway + "|" + iface + "|" + strings.Join(list, ","), nil
}
