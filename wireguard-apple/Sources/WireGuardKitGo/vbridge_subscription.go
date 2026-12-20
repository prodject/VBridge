package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"

	"github.com/amnezia-vpn/amneziawg-apple/pkg/subscription"
)

//export VBridgeWGFetchSubscription
func VBridgeWGFetchSubscription(config *C.char) *C.char {
	var request struct {
		URL  string `json:"url"`
		ETag string `json:"etag"`
	}
	var response struct {
		OK      bool                 `json:"ok"`
		Result  *subscription.Result `json:"result,omitempty"`
		Code    string               `json:"code,omitempty"`
		Message string               `json:"message,omitempty"`
	}
	if config == nil || json.Unmarshal([]byte(C.GoString(config)), &request) != nil {
		response.Code = "invalid_request"
		response.Message = "Invalid multi-link request"
	} else {
		result, err := subscription.Fetch(context.Background(), request.URL, request.ETag)
		if err == nil {
			response.OK = true
			response.Result = result
		} else {
			response.Message = "Unable to load multi-link"
			if failure, ok := err.(*subscription.Error); ok {
				response.Code = failure.Code
				response.Message = failure.Message
			}
		}
	}
	raw, _ := json.Marshal(response)
	return C.CString(string(raw))
}
