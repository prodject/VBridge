package mobile

import "github.com/amnezia-vpn/amneziawg-apple/pkg/nearby"

// ShareControl never exports account authorization. Payloads contain SRTP only.
func ShareControl(request string) string { return nearby.Control(request) }
