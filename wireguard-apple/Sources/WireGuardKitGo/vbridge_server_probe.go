package main

/*
#include <stdlib.h>
*/
import "C"

import "github.com/amnezia-vpn/amneziawg-apple/pkg/serverprobe"

//export VBridgeWGProbeServers
func VBridgeWGProbeServers(config *C.char) *C.char {
	if config == nil {
		return C.CString(`{"samples":[]}`)
	}
	result, err := serverprobe.MeasureJSON(C.GoString(config))
	if err != nil {
		return C.CString(`{"samples":[]}`)
	}
	return C.CString(result)
}
