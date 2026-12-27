// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package main

/*
#include <stdlib.h>
#include <stdint.h>

typedef void (*TaskEventCallback)(char* payload);

typedef void (*InvokeResultCallback)(uint64_t request_id, int success, char* payload);

static void callTaskEventCallback(uintptr_t callback, char* payload) {
	((TaskEventCallback)callback)(payload);
}

static void callInvokeResultCallback(uintptr_t callback, uint64_t request_id, int success, char* payload) {
	((InvokeResultCallback)callback)(request_id, success, payload);
}
*/
import "C"
import (
	"encoding/json"
	"fmt"
	"unsafe"

	nativebridge "github.com/GopeedLab/gopeed/bind/native"
	"github.com/GopeedLab/gopeed/pkg/slim"
)

func main() {}

//export Start
func Start(cfg *C.char) (int, *C.char) {
	var config slim.StartConfig
	if err := json.Unmarshal([]byte(C.GoString(cfg)), &config); err != nil {
		return 0, C.CString(err.Error())
	}
	config.ProductionMode = true
	config.NativeMode = true
	realPort, err := slim.Start(&config)
	if err != nil {
		return 0, C.CString(err.Error())
	}
	nativebridge.ResumeInvokes()
	return realPort, nil
}

//export Stop
func Stop() {
	nativebridge.Stop()
}

//export GetAPIServerState
func GetAPIServerState() *C.char {
	return C.CString(apiServerResult(slim.GetAPIServerState()))
}

//export StartAPIServer
func StartAPIServer() *C.char {
	return C.CString(apiServerResult(slim.StartAPIServer()))
}

//export StopAPIServer
func StopAPIServer() *C.char {
	return C.CString(apiServerResult(slim.StopAPIServer()))
}

//export RestartAPIServer
func RestartAPIServer() *C.char {
	return C.CString(apiServerResult(slim.RestartAPIServer()))
}

func apiServerResult(state *slim.APIServerState, err error) string {
	result := &slim.APIServerOperationResult{State: state}
	if err != nil {
		result.Error = err.Error()
	}
	data, marshalErr := json.Marshal(result)
	if marshalErr != nil {
		return fmt.Sprintf(`{"state":null,"error":%q}`, marshalErr.Error())
	}
	return string(data)
}

//export InvokeAsync
func InvokeAsync(
	method *C.char,
	path *C.char,
	query *C.char,
	body *C.char,
	requestID C.ulonglong,
	callback C.uintptr_t,
) {
	if callback == 0 {
		return
	}
	complete := func(result string, err error) {
		success := C.int(1)
		payload := result
		if err != nil {
			success = 0
			payload = err.Error()
		}
		C.callInvokeResultCallback(
			callback,
			C.uint64_t(requestID),
			success,
			C.CString(payload),
		)
	}
	nativebridge.InvokeAsync(
		C.GoString(method),
		C.GoString(path),
		C.GoString(query),
		C.GoString(body),
		complete,
	)
}

//export SubscribeTaskEvents
func SubscribeTaskEvents(mask C.ulonglong, callback C.uintptr_t) {
	if mask == 0 || callback == 0 {
		slim.SubscribeTaskEvents(0, nil)
		return
	}
	slim.SubscribeTaskEvents(uint64(mask), func(payload string) {
		C.callTaskEventCallback(callback, C.CString(payload))
	})
}

//export FreeCString
func FreeCString(value *C.char) {
	if value != nil {
		C.free(unsafe.Pointer(value))
	}
}
