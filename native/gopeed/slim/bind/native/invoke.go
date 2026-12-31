// Package nativebridge adapts slim dispatch to Desktop C FFI and gomobile.
// Adapted from GopeedLab/gopeed (GNU GPLv3).
package nativebridge

import (
	"errors"
	"fmt"
	"sync"
	"time"

	"github.com/GopeedLab/gopeed/pkg/slim"
)

const StopTimeout = 3 * time.Second

var errNativeBridgeStopping = errors.New("native bridge is stopping")

type invokeRequest struct {
	method string
	path   string
	query  string
	body   string
}

type invokeTask struct {
	id       uint64
	request  invokeRequest
	complete func(result string, err error)
	once     sync.Once
}

func (t *invokeTask) finish(result string, err error) {
	t.once.Do(func() {
		completeCallback(t.complete, result, err)
	})
}

func InvokeAsync(method, path, query, body string, callback func(result string, err error)) {
	if callback == nil {
		return
	}
	task := &invokeTask{
		request: invokeRequest{
			method: method,
			path:   path,
			query:  query,
			body:   body,
		},
		complete: callback,
	}
	if !getInvokeExecutor().submit(task) {
		completeCallback(callback, "", errNativeBridgeStopping)
	}
}

func ResumeInvokes() {
	getInvokeExecutor().resume()
}

func Stop() {
	stopWithin(getInvokeExecutor(), slim.Stop, StopTimeout)
}

func stopWithin(executor *invokeExecutor, cleanup func(), timeout time.Duration) {
	deadline := time.Now().Add(timeout)
	executor.pauseAndWait(time.Until(deadline))

	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		cleanup()
	}()

	remaining := time.Until(deadline)
	if remaining <= 0 {
		return
	}
	timer := time.NewTimer(remaining)
	defer timer.Stop()
	select {
	case <-stopped:
	case <-timer.C:
	}
}

var (
	invokeExecutorOnce sync.Once
	sharedInvoker      *invokeExecutor
)

func getInvokeExecutor() *invokeExecutor {
	invokeExecutorOnce.Do(func() {
		sharedInvoker = newInvokeExecutor(func(request invokeRequest) string {
			return slim.Dispatch(request.method, request.path, request.query, request.body)
		})
	})
	return sharedInvoker
}

type invokeExecutor struct {
	mu        sync.Mutex
	closed    bool
	accepting bool
	nextID    uint64
	pending   map[uint64]*invokeTask
	// Allocated only when shutdown waits for the current pending wave.
	// Protected by mu; nil means no waiter exists for that wave.
	drained   chan struct{}
	handler   func(invokeRequest) string
}

func newInvokeExecutor(handler func(invokeRequest) string) *invokeExecutor {
	return &invokeExecutor{
		handler:   handler,
		accepting: true,
		pending:   make(map[uint64]*invokeTask),
	}
}

func (e *invokeExecutor) submit(task *invokeTask) bool {
	e.mu.Lock()
	if e.closed || !e.accepting {
		e.mu.Unlock()
		return false
	}
	taskID := e.nextID
	e.nextID++
	task.id = taskID
	e.pending[taskID] = task
	e.mu.Unlock()

	go e.run(task)
	return true
}

func (e *invokeExecutor) run(task *invokeTask) {
	var (
		result string
		err    error
	)
	func() {
		defer func() {
			if r := recover(); r != nil {
				err = fmt.Errorf("native invoke panic: %v", r)
			}
		}()
		result = e.handler(task.request)
	}()

	e.mu.Lock()
	_, stillPending := e.pending[task.id]
	if stillPending {
		delete(e.pending, task.id)
		if len(e.pending) == 0 && e.drained != nil {
			close(e.drained)
			e.drained = nil
		}
	}
	e.mu.Unlock()

	if stillPending {
		task.finish(result, err)
	}
}

func (e *invokeExecutor) resume() {
	e.mu.Lock()
	defer e.mu.Unlock()
	if !e.closed {
		e.accepting = true
	}
}

func (e *invokeExecutor) pauseAndWait(timeout time.Duration) bool {
	e.mu.Lock()
	e.accepting = false
	if len(e.pending) == 0 {
		e.mu.Unlock()
		return true
	}
	if timeout > 0 && e.drained == nil {
		e.drained = make(chan struct{})
	}
	drained := e.drained
	e.mu.Unlock()

	if timeout > 0 {
		timer := time.NewTimer(timeout)
		defer timer.Stop()
		select {
		case <-drained:
			return true
		case <-timer.C:
		}
	}

	e.mu.Lock()
	stale := make([]*invokeTask, 0, len(e.pending))
	for id, task := range e.pending {
		stale = append(stale, task)
		delete(e.pending, id)
	}
	if len(stale) > 0 && e.drained != nil {
		close(e.drained)
		e.drained = nil
	}
	e.mu.Unlock()

	for _, task := range stale {
		task.finish("", errNativeBridgeStopping)
	}
	return len(stale) == 0
}

func completeCallback(callback func(result string, err error), result string, err error) {
	defer func() { _ = recover() }()
	callback(result, err)
}
