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
	bytes := 8 * 1024 * 1024
	if runtime.GOOS == "ios" {
		bytes = 1024 * 1024
	}
	if udp, ok := conn.(interface{ SetReadBuffer(int) error }); ok {
		if err := udp.SetReadBuffer(bytes); err != nil {
			log.Printf("proxy: [conn %d] TURN UDP receive buffer request %d bytes failed, keeping OS buffer: %v", connIdx, bytes, err)
		}
	}
}
