// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package slim

import (
	"encoding/json"
	"errors"
	"net/url"
	"strings"
	"sync"

	"github.com/GopeedLab/gopeed/pkg/base"
)

var (
	runtimeMu  sync.RWMutex
	activeEng  *Engine
	subMu      sync.RWMutex
	subMask    TaskEventMask
	subHandler TaskEventListener
)

func Start(cfg *StartConfig) (int, error) {
	runtimeMu.Lock()
	defer runtimeMu.Unlock()
	if activeEng != nil {
		activeEng.Stop()
		activeEng = nil
	}
	eng, err := NewEngine(cfg)
	if err != nil {
		return 0, err
	}
	subMu.RLock()
	mask, listener := subMask, subHandler
	subMu.RUnlock()
	if mask != 0 && listener != nil {
		eng.SubscribeTaskEvents(mask, listener)
	}
	activeEng = eng
	return 0, nil
}

func Stop() {
	runtimeMu.Lock()
	eng := activeEng
	activeEng = nil
	runtimeMu.Unlock()
	if eng != nil {
		eng.Stop()
	}
}

func SubscribeTaskEvents(mask uint64, listener TaskEventListener) {
	subMu.Lock()
	subMask = TaskEventMask(mask)
	subHandler = listener
	subMu.Unlock()

	runtimeMu.RLock()
	eng := activeEng
	runtimeMu.RUnlock()
	if eng != nil {
		eng.SubscribeTaskEvents(TaskEventMask(mask), listener)
	}
}

func GetAPIServerState() (*APIServerState, error) {
	return &APIServerState{}, nil
}

func StartAPIServer() (*APIServerState, error) {
	return &APIServerState{}, errors.New("api server is disabled in slim build")
}

func StopAPIServer() (*APIServerState, error) {
	return &APIServerState{}, nil
}

func RestartAPIServer() (*APIServerState, error) {
	return &APIServerState{}, errors.New("api server is disabled in slim build")
}

func marshalResult(v any) string {
	data, err := json.Marshal(v)
	if err != nil {
		fallback, _ := json.Marshal(NewErrorResult(err.Error()))
		return string(fallback)
	}
	return string(data)
}

func Dispatch(method, rawPath, rawQuery, body string) string {
	runtimeMu.RLock()
	eng := activeEng
	runtimeMu.RUnlock()
	if eng == nil {
		return marshalResult(NewErrorResult("engine is not running"))
	}

	method = strings.ToUpper(strings.TrimSpace(method))
	cleanPath := strings.TrimSpace(rawPath)
	// The common status request has no query. All query consumers only
	// read values, so a nil map has the same result as an empty one.
	var query url.Values
	if rawQuery != "" {
		query, _ = url.ParseQuery(rawQuery)
		if query == nil {
			query = url.Values{}
		}
	}
	bodyBytes := []byte(body)

	switch {
	case method == "POST" && cleanPath == "/api/v1/tasks":
		var req CreateTask
		if err := json.Unmarshal(bodyBytes, &req); err != nil {
			return marshalResult(NewErrorResult(err.Error(), CodeInvalidParam))
		}
		if req.Req == nil {
			return marshalResult(NewErrorResult("param invalid: req", CodeInvalidParam))
		}
		id, err := eng.CreateDirect(req.Req, req.Opts)
		if err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewOkResult(id))

	case method == "POST" && cleanPath == "/api/v1/tasks/batch":
		var req base.CreateTaskBatch
		if err := json.Unmarshal(bodyBytes, &req); err != nil {
			return marshalResult(NewErrorResult(err.Error(), CodeInvalidParam))
		}
		if len(req.Reqs) == 0 {
			return marshalResult(NewErrorResult("param invalid: reqs", CodeInvalidParam))
		}
		res, err := eng.CreateDirectBatchWithResult(&req)
		if err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewOkResult(res))

	case method == "GET" && cleanPath == "/api/v1/tasks":
		return marshalResult(NewOkResult(eng.GetTasksByFilter(taskFilterFromQuery(query))))

	case method == "PUT" && cleanPath == "/api/v1/tasks/pause":
		if err := eng.Pause(taskFilterFromQuery(query)); err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewNilResult())

	case method == "PUT" && cleanPath == "/api/v1/tasks/continue":
		if err := eng.Continue(taskFilterFromQuery(query)); err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewNilResult())

	case method == "DELETE" && cleanPath == "/api/v1/tasks":
		if err := eng.Delete(taskFilterFromQuery(query), query.Get("force") == "true"); err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewNilResult())

	case method == "GET" && cleanPath == "/api/v1/config":
		return marshalResult(NewOkResult(eng.GetConfig()))

	case method == "PUT" && cleanPath == "/api/v1/config":
		var cfg base.DownloaderStoreConfig
		if err := json.Unmarshal(bodyBytes, &cfg); err != nil {
			return marshalResult(NewErrorResult(err.Error(), CodeInvalidParam))
		}
		if err := eng.PutConfig(&cfg); err != nil {
			return marshalResult(NewErrorResult(err.Error()))
		}
		return marshalResult(NewNilResult())
	}

	if strings.HasPrefix(cleanPath, "/api/v1/tasks/") {
		rest := strings.TrimPrefix(cleanPath, "/api/v1/tasks/")
		rawID, suffix, hasSuffix := strings.Cut(rest, "/")
		id, err := url.PathUnescape(rawID)
		if err != nil || id == "" {
			return marshalResult(NewErrorResult("param invalid: id", CodeInvalidParam))
		}

		if !hasSuffix {
			switch method {
			case "GET":
				task := eng.GetTask(id)
				if task == nil {
					return marshalResult(NewErrorResult("task not found", CodeTaskNotFound))
				}
				return marshalResult(NewOkResult(task))
			case "PATCH":
				var req PatchTask
				if err := json.Unmarshal(bodyBytes, &req); err != nil {
					return marshalResult(NewErrorResult(err.Error(), CodeInvalidParam))
				}
				if err := eng.Patch(id, req.Req, req.Opts); err != nil {
					if errors.Is(err, ErrTaskNotFound) {
						return marshalResult(NewErrorResult("task not found", CodeTaskNotFound))
					}
					return marshalResult(NewErrorResult(err.Error()))
				}
				return marshalResult(NewNilResult())
			case "DELETE":
				if err := eng.Delete(&TaskFilter{IDs: []string{id}}, query.Get("force") == "true"); err != nil {
					return marshalResult(NewErrorResult(err.Error()))
				}
				return marshalResult(NewNilResult())
			}
		} else if !strings.Contains(suffix, "/") {
			// Accept exactly one suffix, as with the previous two-part
			// route. Never interpret an extra segment as an action.
			switch suffix {
			case "status":
				if method == "GET" {
					status, err := eng.RuntimeStatus(id)
					if err != nil {
						if errors.Is(err, ErrTaskNotFound) {
							return marshalResult(NewErrorResult("task not found", CodeTaskNotFound))
						}
						return marshalResult(NewErrorResult(err.Error()))
					}
					// This successful, concrete status envelope needs no
					// additional marshaled byte slice before returning a
					// string. Encode has the same default JSON semantics as
					// Marshal, with one trailing LF. Keep the original
					// generic error fallback and never reuse the builder.
					result := NewOkResult(status)
					var payload strings.Builder
					if encodeErr := json.NewEncoder(&payload).Encode(result); encodeErr != nil {
						fallback, _ := json.Marshal(NewErrorResult(encodeErr.Error()))
						return string(fallback)
					}
					return strings.TrimSuffix(payload.String(), "\n")
				}
			case "pause":
				if method == "PUT" {
					if err := eng.Pause(&TaskFilter{IDs: []string{id}}); err != nil {
						return marshalResult(NewErrorResult(err.Error()))
					}
					return marshalResult(NewNilResult())
				}
			case "continue":
				if method == "PUT" {
					if err := eng.Continue(&TaskFilter{IDs: []string{id}}); err != nil {
						return marshalResult(NewErrorResult(err.Error()))
					}
					return marshalResult(NewNilResult())
				}
			}
		}
	}

	return marshalResult(NewErrorResult("route not found: "+method+" "+cleanPath, CodeInvalidParam))
}

func taskFilterFromQuery(query url.Values) *TaskFilter {
	f := &TaskFilter{IDs: query["id"]}
	for _, s := range query["status"] {
		f.Statuses = append(f.Statuses, base.Status(s))
	}
	for _, s := range query["notStatus"] {
		f.NotStatuses = append(f.NotStatuses, base.Status(s))
	}
	return f
}
