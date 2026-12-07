package main

/*
#include <stdlib.h>
*/
import "C"

import "github.com/amnezia-vpn/amneziawg-apple/pkg/nearby"

//export VBridgeShareControl
func VBridgeShareControl(request *C.char) *C.char {
	return C.CString(nearby.Control(C.GoString(request)))
}
