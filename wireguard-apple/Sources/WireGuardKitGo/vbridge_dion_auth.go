package main

/*
#include <stdint.h>
#include <stdlib.h>
typedef int32_t (*dion_save_fn)(const char *json);
static int32_t callDIONSave(void *fn, const char *json) {
 return ((dion_save_fn)fn)(json);
}
*/
import "C"

import (
	"encoding/json"
	"errors"
	"github.com/amnezia-vpn/amneziawg-apple/pkg/proxy"
	"unsafe"
)

//export VBridgeWGSetDIONAuthorization
func VBridgeWGSetDIONAuthorization(raw *C.char, callback unsafe.Pointer) C.int32_t {
	if raw == nil || C.GoString(raw) == "" {
		proxy.ClearDIONAuthorization()
		return 1
	}
	var auth proxy.DIONAuthorization
	if json.Unmarshal([]byte(C.GoString(raw)), &auth) != nil || callback == nil {
		return 0
	}
	err := proxy.SetDIONAuthorization(auth, func(next proxy.DIONAuthorization) error {
		data, err := json.Marshal(next)
		if err != nil {
			return err
		}
		c := C.CString(string(data))
		defer C.free(unsafe.Pointer(c))
		if C.callDIONSave(callback, c) != 1 {
			return errors.New("DION authorization persistence failed")
		}
		return nil
	})
	if err != nil {
		return 0
	}
	return 1
}
