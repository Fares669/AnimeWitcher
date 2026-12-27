// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package libgopeed

// #cgo LDFLAGS: -static-libstdc++
import "C"
import (
	"encoding/json"

	nativebridge "github.com/GopeedLab/gopeed/bind/native"
	"github.com/GopeedLab/gopeed/pkg/slim"
)

func Start(cfg string) (int, error) {
	var config slim.StartConfig
	if err := json.Unmarshal([]byte(cfg), &config); err != nil {
		return 0, err
	}
	config.ProductionMode = true
	config.NativeMode = true
	port, err := slim.Start(&config)
	if err == nil {
		nativebridge.ResumeInvokes()
	}
	return port, err
}

func Stop() {
	nativebridge.Stop()
}

func GetAPIServerState() string {
	return apiServerResult(slim.GetAPIServerState())
}

func StartAPIServer() string {
	return apiServerResult(slim.StartAPIServer())
}

func StopAPIServer() string {
	return apiServerResult(slim.StopAPIServer())
}

func RestartAPIServer() string {
	return apiServerResult(slim.RestartAPIServer())
}

func apiServerResult(state *slim.APIServerState, err error) string {
	result := &slim.APIServerOperationResult{State: state}
	if err != nil {
		result.Error = err.Error()
	}
	data, _ := json.Marshal(result)
	return string(data)
}

type InvokeResultListener interface {
	OnResult(requestID int64, success bool, payload string)
}

func InvokeAsync(method, path, query, body string, requestID int64, listener InvokeResultListener) {
	if listener == nil {
		return
	}
	nativebridge.InvokeAsync(method, path, query, body, func(result string, err error) {
		if err != nil {
			listener.OnResult(requestID, false, err.Error())
			return
		}
		listener.OnResult(requestID, true, result)
	})
}

type TaskEventListener interface {
	OnTaskEvent(payload string)
}

func SubscribeTaskEvents(mask int64, listener TaskEventListener) {
	if mask == 0 || listener == nil {
		slim.SubscribeTaskEvents(0, nil)
		return
	}
	slim.SubscribeTaskEvents(uint64(mask), listener.OnTaskEvent)
}

func LiveActivityTaskEventMask() int64 {
	return int64(slim.AllTaskEventMask)
}
