// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher (GNU GPLv3).
package nativebridge

import (
	"crypto/sha256"
	"fmt"
	"runtime"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

type invokeDrainObservation struct {
	path   string
	result string
	err    string
}

func drainReceive[T any](t *testing.T, ch <-chan T) T {
	t.Helper()
	select {
	case value := <-ch:
		return value
	case <-time.After(15 * time.Second):
		t.Fatal("timed out waiting for controlled native invocation")
		var zero T
		return zero
	}
}

func drainWire(request invokeRequest) string {
	return strings.Join([]string{request.method, request.path, request.query, request.body}, "|")
}

func drainRequest(path string) invokeRequest {
	return invokeRequest{method: "GET", path: path, query: "x=1", body: ""}
}

func drainTask(request invokeRequest, results chan<- invokeDrainObservation) *invokeTask {
	return &invokeTask{
		request: request,
		complete: func(result string, err error) {
			observation := invokeDrainObservation{path: request.path, result: result}
			if err != nil {
				observation.err = err.Error()
			}
			results <- observation
		},
	}
}

func drainSubmit(t *testing.T, executor *invokeExecutor, request invokeRequest, results chan<- invokeDrainObservation) *invokeTask {
	t.Helper()
	task := drainTask(request, results)
	if !executor.submit(task) {
		t.Fatalf("request %s unexpectedly rejected", request.path)
	}
	return task
}

func drainCheck(t *testing.T, got invokeDrainObservation, request invokeRequest, failure string) string {
	t.Helper()
	want := invokeDrainObservation{path: request.path, result: drainWire(request)}
	if failure != "" {
		want.result = ""
		want.err = failure
	}
	if got != want {
		t.Fatalf("callback %+v, want %+v", got, want)
	}
	return got.path + "|" + got.result + "|" + got.err
}

func drainState(t *testing.T, executor *invokeExecutor, pending int, accepting bool) {
	t.Helper()
	executor.mu.Lock()
	defer executor.mu.Unlock()
	if len(executor.pending) != pending || executor.accepting != accepting {
		t.Fatalf("pending/accepting got %d/%v, want %d/%v",
			len(executor.pending), executor.accepting, pending, accepting)
	}
}

type drainGate struct {
	entered chan struct{}
	left    chan struct{}
	release chan struct{}
	once    sync.Once
}

func newDrainGate(t *testing.T, capacity int) *drainGate {
	t.Helper()
	gate := &drainGate{
		entered: make(chan struct{}, capacity),
		left:    make(chan struct{}, capacity),
		release: make(chan struct{}),
	}
	t.Cleanup(gate.open)
	return gate
}

func (g *drainGate) open() {
	g.once.Do(func() { close(g.release) })
}

func (g *drainGate) handle(request invokeRequest) string {
	g.entered <- struct{}{}
	<-g.release
	g.left <- struct{}{}
	return drainWire(request)
}

func drainPause(executor *invokeExecutor, timeout time.Duration) <-chan bool {
	done := make(chan bool, 1)
	go func() { done <- executor.pauseAndWait(timeout) }()
	return done
}

func drainAwaitPaused(t *testing.T, executor *invokeExecutor) {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for {
		executor.mu.Lock()
		accepting := executor.accepting
		executor.mu.Unlock()
		if !accepting {
			return
		}
		if time.Now().After(deadline) {
			t.Fatal("pause never closed native admission")
		}
		runtime.Gosched()
	}
}

// Actual submit/run/finish path: 4096 independent status-like callbacks and
// 16 overlapping waves of eight held requests. No engine, network or files.
func invokeDrainOrdinaryFixture(t *testing.T) (int, string) {
	t.Helper()
	results := make(chan invokeDrainObservation, 8)
	trace := make([]string, 0, 4096+16*8)
	// Handler never mutates the map. All gates are allocated before use so
	// worker access cannot race later fixture setup.
	gates := make(map[string]*drainGate)
	for wave := 0; wave < 16; wave++ {
		gate := newDrainGate(t, 8)
		for index := 0; index < 8; index++ {
			gates[fmt.Sprintf("wave/%02d/%02d", wave, index)] = gate
		}
	}
	executor := newInvokeExecutor(func(request invokeRequest) string {
		if gate := gates[request.path]; gate != nil {
			return gate.handle(request)
		}
		return drainWire(request)
	})
	for index := 0; index < 4096; index++ {
		request := drainRequest(fmt.Sprintf("/api/v1/tasks/%d/status", index))
		drainSubmit(t, executor, request, results)
		trace = append(trace, drainCheck(t, drainReceive(t, results), request, ""))
		// The real run method removes the entry before delivering the
		// callback, so each next submit begins a new pending wave.
		drainState(t, executor, 0, true)
	}
	for wave := 0; wave < 16; wave++ {
		requests := make(map[string]invokeRequest)
		gate := gates[fmt.Sprintf("wave/%02d/00", wave)]
		for index := 0; index < 8; index++ {
			request := drainRequest(fmt.Sprintf("wave/%02d/%02d", wave, index))
			requests[request.path] = request
			drainSubmit(t, executor, request, results)
		}
		for index := 0; index < 8; index++ {
			drainReceive(t, gate.entered)
		}
		drainState(t, executor, 8, true)
		gate.open()
		waveTrace := make([]string, 0, 8)
		for index := 0; index < 8; index++ {
			got := drainReceive(t, results)
			request, ok := requests[got.path]
			if !ok {
				t.Fatalf("unexpected or duplicate callback %v", got)
			}
			delete(requests, got.path)
			waveTrace = append(waveTrace, drainCheck(t, got, request, ""))
		}
		sort.Strings(waveTrace)
		trace = append(trace, waveTrace...)
		drainState(t, executor, 0, true)
	}
	if !executor.pauseAndWait(0) {
		t.Fatal("idle pause unexpectedly reported stale requests")
	}
	drainState(t, executor, 0, false)
	executor.resume()
	return len(trace), fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(trace, "\n"))))
}

func TestInvokeDrainOrdinaryWork(t *testing.T) {
	count, wire := invokeDrainOrdinaryFixture(t)
	fmt.Printf("C39_INVOKE_WIRE %d %s\n", count, wire)
}

// This exact sequence exercises multiple waiters on the same pending wave,
// timeout/fail-fast forced drains, resumption/new IDs, and a late old worker
// while a new wave is being drained. Waiter admission is synchronized under
// the actual executor mutex, not by sleeping or guessing scheduler order.
func invokeDrainControlFixture(t *testing.T, awaitLate func()) (int, string, <-chan invokeDrainObservation) {
	t.Helper()
	const wait = 60 * time.Second
	paths := []string{"shared", "forced", "new", "timeout", "zero-with-waiter"}
	gates := make(map[string]*drainGate)
	for _, path := range paths {
		gates[path] = newDrainGate(t, 1)
	}
	results := make(chan invokeDrainObservation, 16)
	trace := make([]string, 0, 5)
	executor := newInvokeExecutor(func(request invokeRequest) string {
		return gates[request.path].handle(request)
	})
	launch := func(path string) *invokeTask {
		task := drainSubmit(t, executor, drainRequest(path), results)
		drainReceive(t, gates[path].entered)
		return task
	}
	finish := func(path, failure string) {
		trace = append(trace, drainCheck(t, drainReceive(t, results), drainRequest(path), failure))
	}

	launch("shared")
	first := drainPause(executor, wait)
	drainAwaitPaused(t, executor)
	rejected := drainTask(drainRequest("rejected"), results)
	if executor.submit(rejected) {
		t.Fatal("new admission during pause")
	}
	executor.resume()
	second := drainPause(executor, wait)
	drainAwaitPaused(t, executor)
	gates["shared"].open()
	finish("shared", "")
	if !drainReceive(t, first) || !drainReceive(t, second) {
		t.Fatal("natural drain did not release both waiters")
	}
	drainState(t, executor, 0, false)

	executor.resume()
	old := launch("forced")
	if executor.pauseAndWait(0) {
		t.Fatal("zero-budget pause must force the held request")
	}
	finish("forced", errNativeBridgeStopping.Error())
	drainState(t, executor, 0, false)
	executor.resume()
	next := launch("new")
	if next.id == old.id {
		t.Fatal("resumed generation reused a request ID")
	}
	third := drainPause(executor, wait)
	drainAwaitPaused(t, executor)
	gates["forced"].open()
	drainReceive(t, gates["forced"].left)
	// The paired source witness can additionally wait for the actual old
	// run method to return before checking the still-held new generation.
	if awaitLate != nil {
		awaitLate()
	}
	drainState(t, executor, 1, false)
	select {
	case <-third:
		t.Fatal("late worker released the new wave before it drained")
	default:
	}
	gates["new"].open()
	finish("new", "")
	if !drainReceive(t, third) {
		t.Fatal("resumed generation failed to drain")
	}

	executor.resume()
	launch("timeout")
	if executor.pauseAndWait(5 * time.Millisecond) {
		t.Fatal("deadline should force a deliberately held request")
	}
	finish("timeout", errNativeBridgeStopping.Error())
	gates["timeout"].open()
	drainReceive(t, gates["timeout"].left)
	drainState(t, executor, 0, false)

	executor.resume()
	launch("zero-with-waiter")
	fourth := drainPause(executor, wait)
	drainAwaitPaused(t, executor)
	if executor.pauseAndWait(0) {
		t.Fatal("zero-budget pause did not force the current wave")
	}
	finish("zero-with-waiter", errNativeBridgeStopping.Error())
	if !drainReceive(t, fourth) {
		t.Fatal("already waiting pause did not observe the forced drain")
	}
	gates["zero-with-waiter"].open()
	drainReceive(t, gates["zero-with-waiter"].left)
	drainState(t, executor, 0, false)
	if len(results) != 0 {
		t.Fatal("unexpected late or duplicate callback")
	}
	return len(trace), fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(trace, "\n")))), results
}

func TestInvokeDrainControlWork(t *testing.T) {
	count, wire, _ := invokeDrainControlFixture(t, nil)
	fmt.Printf("C39_INVOKE_CONTROL_WIRE %d %s\n", count, wire)
}

func TestInvokeDrainPanicAndStop(t *testing.T) {
	results := make(chan invokeDrainObservation, 2)
	executor := newInvokeExecutor(func(request invokeRequest) string {
		if request.path == "panic" {
			panic("fixture handler")
		}
		return drainWire(request)
	})
	request := drainRequest("panic")
	drainSubmit(t, executor, request, results)
	drainCheck(t, drainReceive(t, results), request, "native invoke panic: fixture handler")

	callbackEntered := make(chan struct{}, 1)
	if !executor.submit(&invokeTask{
		request: drainRequest("callback-panic"),
		complete: func(_ string, _ error) {
			callbackEntered <- struct{}{}
			panic("fixture callback")
		},
	}) {
		t.Fatal("callback panic fixture rejected")
	}
	drainReceive(t, callbackEntered)
	request = drainRequest("after-panic")
	drainSubmit(t, executor, request, results)
	drainCheck(t, drainReceive(t, results), request, "")

	// Exercise the actual stop helper with only controlled cleanup. It must
	// still start cleanup even after the invocation budget is exhausted.
	gate := newDrainGate(t, 1)
	stopping := newInvokeExecutor(gate.handle)
	request = drainRequest("stop-zero-budget")
	drainSubmit(t, stopping, request, results)
	drainReceive(t, gate.entered)
	cleaned := make(chan struct{})
	stopWithin(stopping, func() { close(cleaned) }, 0)
	drainCheck(t, drainReceive(t, results), request, errNativeBridgeStopping.Error())
	drainReceive(t, cleaned)
	gate.open()
	drainReceive(t, gate.left)
	drainState(t, stopping, 0, false)

	// A graceful stop waits for pending handlers. The cleanup then runs.
	gracefulGate := newDrainGate(t, 1)
	graceful := newInvokeExecutor(gracefulGate.handle)
	request = drainRequest("stop-gracefully")
	drainSubmit(t, graceful, request, results)
	drainReceive(t, gracefulGate.entered)
	gracefulCleaned := make(chan struct{})
	stopped := make(chan struct{})
	go func() {
		stopWithin(graceful, func() { close(gracefulCleaned) }, 60*time.Second)
		close(stopped)
	}()
	drainAwaitPaused(t, graceful)
	select {
	case <-gracefulCleaned:
		t.Fatal("cleanup ran before pending request drained")
	default:
	}
	gracefulGate.open()
	drainCheck(t, drainReceive(t, results), request, "")
	drainReceive(t, gracefulCleaned)
	drainReceive(t, stopped)
	drainState(t, graceful, 0, false)

	// The remaining stop budget also bounds a cleanup that has not ended.
	cleanupGate := newDrainGate(t, 1)
	finished := make(chan struct{})
	empty := newInvokeExecutor(drainWire)
	stopWithin(empty, func() {
		cleanupGate.handle(drainRequest("held-cleanup"))
		close(finished)
	}, 5*time.Millisecond)
	drainReceive(t, cleanupGate.entered)
	select {
	case <-finished:
		t.Fatal("held cleanup unexpectedly completed")
	default:
	}
	cleanupGate.open()
	drainReceive(t, finished)
}

func TestInvokeDrainAllocationWork(t *testing.T) {
	result := testing.Benchmark(func(b *testing.B) {
		executor := newInvokeExecutor(func(request invokeRequest) string { return request.path })
		request := drainRequest("/api/v1/tasks/id/status")
		done := make(chan string, 1)
		complete := func(result string, err error) {
			if err != nil {
				done <- err.Error()
				return
			}
			done <- result
		}
		b.ReportAllocs()
		b.ResetTimer()
		for index := 0; index < b.N; index++ {
			if !executor.submit(&invokeTask{request: request, complete: complete}) {
				b.Fatal("benchmark request rejected")
			}
			if got := <-done; got != request.path {
				b.Fatalf("unexpected benchmark callback %q", got)
			}
		}
	})
	fmt.Printf("C39_INVOKE_ALLOC serial %d %d\n", result.AllocsPerOp(), result.AllocedBytesPerOp())
}
