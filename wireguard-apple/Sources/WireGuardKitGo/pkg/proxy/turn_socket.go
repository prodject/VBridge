package proxy

import (
	"log"
	"net"
	"runtime"
)

// TURN control UDP sockets carry the data too. Give their receive queues
// room for SRTP bursts; a socket-buffer failure must not prevent connecting.
// iOS extensions have a much tighter memory budget than desktop processes.
func tuneTURNReadBuffer(conn net.PacketConn, connIdx int) {
	if runtime.GOOS == "ios" {
		// Preserve the previously working NE socket defaults. A per-socket
		// megabyte request multiplies by the worker count (30 by default),
		// outside Go's GOMEMLIMIT. Desktop tuning must not spend that budget.
		return
	}
	bytes := 8 * 1024 * 1024
	if udp, ok := conn.(interface{ SetReadBuffer(int) error }); ok {
		if err := udp.SetReadBuffer(bytes); err != nil {
			log.Printf("proxy: [conn %d] TURN UDP receive buffer request %d bytes failed, keeping OS buffer: %v", connIdx, bytes, err)
		}
	}
}
