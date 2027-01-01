package slim

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
)

// Real scheduleNext with an archived row, paused row, active task at
// capacity, an already deleted waiter, and N live waiters. No task can be
// started in these lanes: no storage, native fetcher or network is used.
func scheduleSortEngine(waiters int) (*Engine, []*Task) {
	e := &Engine{
		config: &base.DownloaderStoreConfig{MaxRunning: 1},
		tasks:  make(map[string]*Task),
	}
	rows := make([]*Task, 0, waiters+4)
	add := func(id string, status base.Status, deleted bool) {
		date := time.Unix(int64(len(rows)+1), 0).UTC()
		task := &Task{
			ID: id, Status: status, CreatedAt: date, UpdatedAt: date,
		}
		task.deleted.Store(deleted)
		e.tasks[id] = task
		rows = append(rows, task)
	}
	add("archived", base.DownloadStatusDone, false)
	add("paused", base.DownloadStatusPause, false)
	add("running", base.DownloadStatusRunning, false)
	add("deleted-waiter", base.DownloadStatusWait, true)
	for i := 0; i < waiters; i++ {
		add(fmt.Sprintf("waiter-%03d", i), base.DownloadStatusWait, false)
	}
	return e, rows
}

func scheduleSortStates(rows []*Task) string {
	var snapshots []string
	for _, row := range rows {
		row.statusMu.Lock()
		snapshots = append(snapshots, fmt.Sprintf("%s|%s|%t|%d|%d|%t|%t",
			row.ID, row.Status, row.deleted.Load(), row.runGeneration, row.UpdatedAt.UnixNano(),
			row.Progress == nil, row.Error == nil))
		row.statusMu.Unlock()
	}
	return strings.Join(snapshots, "\n")
}

func scheduleSortBlockedFixture(t *testing.T, waiters, calls int) string {
	t.Helper()
	e, rows := scheduleSortEngine(waiters)
	before := scheduleSortStates(rows)
	var callbacks int
	e.SubscribeTaskEvents(AllTaskEventMask, func(string) { callbacks++ })
	for i := 0; i < calls; i++ {
		e.scheduleNext()
	}
	after := scheduleSortStates(rows)
	if before != after || callbacks != 0 {
		t.Fatalf("capacity-blocked states or callbacks changed: before=%q after=%q callbacks=%d",
			before, after, callbacks)
	}
	return fmt.Sprintf("%x", sha256.Sum256([]byte(after)))
}

func TestScheduleSortBlockedWork(t *testing.T) {
	for _, lane := range []struct {
		name    string
		waiters int
		calls   int
	}{
		{"empty", 0, 4096},
		{"single", 1, 512},
		{"multiple", 3, 128},
	} {
		wire := scheduleSortBlockedFixture(t, lane.waiters, lane.calls)
		fmt.Printf("C44_SCHEDULE_WIRE %s %d %s\n", lane.name, lane.calls, wire)
	}
}

func scheduleSortReceive[T any](t *testing.T, ch <-chan T) T {
	t.Helper()
	select {
	case value := <-ch:
		return value
	case <-time.After(10 * time.Second):
		t.Fatal("timed out waiting for actual native scheduler")
		var zero T
		return zero
	}
}

// Use the real native scheduler with in-memory storage and unsupported
// empty task metadata; buildFetcher fails before opening any fetcher or
// file. Lock only task.mu before the initial scheduleNext call, not
// statusMu. Real startTask is therefore free to mark/persist/emit each
// task, and each new runTask waits before its controlled failure. This
// guarantees we observe admission order without a failure from one
// worker racing the same scheduler's admission loop for the next row.
func scheduleSortStartFixture(t *testing.T, count int) (int, string) {
	t.Helper()
	storage := NewMemStorage()
	if err := storage.Setup([]string{bucketTask, bucketSave, bucketConfig}); err != nil {
		t.Fatal(err)
	}
	e := &Engine{
		config:  &base.DownloaderStoreConfig{MaxRunning: count},
		storage: storage,
		tasks:   make(map[string]*Task),
	}
	// Include excluded rows. No mutation or callback is permitted for them.
	archived := &Task{ID: "archive", Status: base.DownloadStatusDone}
	deleted := &Task{ID: "deleted", Status: base.DownloadStatusWait}
	deleted.deleted.Store(true)
	e.tasks[archived.ID], e.tasks[deleted.ID] = archived, deleted

	tasks := make([]*Task, count)
	held := make(map[*Task]bool, count)
	for i := count - 1; i >= 0; i-- {
		id := fmt.Sprintf("start-%02d", i)
		// Distinct creation times make ascending order observable.
		task := &Task{ID: id, Status: base.DownloadStatusWait,
			CreatedAt: time.Unix(int64(i+1), 0).UTC()}
		tasks[i] = task
		e.tasks[id] = task
		task.mu.Lock()
		held[task] = true
	}
	defer func() {
		// A failed assertion still unblocks every deliberately held worker.
		for _, task := range tasks {
			if held[task] {
				task.mu.Unlock()
			}
		}
	}()

	events := make(chan string, count*2+4)
	e.SubscribeTaskEvents(AllTaskEventMask, func(payload string) { events <- payload })
	var trace []string
	check := func(task *Task, eventType string, failure string) {
		t.Helper()
		got := scheduleSortReceive(t, events)
		raw, err := json.Marshal(TaskEvent{
			Type: eventType, TaskID: task.ID, Error: failure,
		})
		if err != nil || got != string(raw) {
			t.Fatalf("task %s callback got %q, want %q (error %v)", task.ID, got, raw, err)
		}
		trace = append(trace, got)
	}
	load := func(task *Task) *Task {
		t.Helper()
		var row Task
		exists, err := storage.Get(bucketTask, task.ID, &row)
		if err != nil || !exists {
			t.Fatalf("missing durable row %s: %v", task.ID, err)
		}
		return &row
	}

	// This actual call must start all selected rows in CreatedAt order.
	// They are held before buildFetcher, so failure scheduling cannot
	// overlap this initial admission loop.
	e.scheduleNext()
	for _, task := range tasks {
		check(task, "task.start", "")
		task.statusMu.Lock()
		status, generation := task.Status, task.runGeneration
		task.statusMu.Unlock()
		if status != base.DownloadStatusRunning || generation != 1 {
			t.Fatalf("task %s not admitted once: %s/%d", task.ID, status, generation)
		}
		row := load(task)
		if row.Status != base.DownloadStatusRunning ||
			row.Error != nil || row.Progress == nil ||
			!row.CreatedAt.Equal(task.CreatedAt) || row.UpdatedAt.IsZero() {
			t.Fatalf("wrong durable admission for %s: %+v", task.ID, row)
		}
	}

	// Release one real runTask at a time. It fails with the authoritative
	// unsupported protocol error and invokes the real scheduleNext again.
	// Other selected rows already run; no further waiting task can start.
	for _, task := range tasks {
		held[task] = false
		task.mu.Unlock()
		check(task, "task.error", ErrUnsupportedProtocol.Error())
		row := load(task)
		wantError := newTaskError(ErrUnsupportedProtocol)
		if row.Status != base.DownloadStatusError || row.Error == nil ||
			row.Error.Code != wantError.Code || row.Error.Detail != wantError.Detail ||
			row.Progress == nil || row.Progress.Speed != 0 ||
			!row.CreatedAt.Equal(task.CreatedAt) || row.UpdatedAt.IsZero() {
			t.Fatalf("wrong durable failure for %s: %+v", task.ID, row)
		}
		task.statusMu.Lock()
		status, generation := task.Status, task.runGeneration
		task.statusMu.Unlock()
		if status != base.DownloadStatusError || generation != 1 {
			t.Fatalf("task %s failed unexpectedly: %s/%d", task.ID, status, generation)
		}
		// Compare durable semantically stable fields, not the wall-clock
		// UpdatedAt values (each successful write gets its real timestamp).
		trace = append(trace, fmt.Sprintf("%s|%s|%s|%s|%d", row.ID,
			row.Status, row.Error.Code, row.Error.Detail, row.Progress.Speed))
	}

	// All Add calls happened before admission returned; wait for the
	// actual runTasks including their final scheduler pass with a bound.
	done := make(chan struct{})
	go func() {
		e.wg.Wait()
		close(done)
	}()
	scheduleSortReceive(t, done)
	if len(events) != 0 {
		t.Fatal("unexpected additional start/error callbacks")
	}
	if archived.Status != base.DownloadStatusDone ||
		deleted.Status != base.DownloadStatusWait || !deleted.deleted.Load() {
		t.Fatal("excluded rows changed")
	}
	for _, task := range []*Task{archived, deleted} {
		var row Task
		exists, err := storage.Get(bucketTask, task.ID, &row)
		if err != nil || exists {
			t.Fatalf("excluded row %s unexpectedly persisted: %v/%v", task.ID, exists, err)
		}
	}
	return len(trace), fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(trace, "\n"))))
}

func TestScheduleSortStartWork(t *testing.T) {
	for _, count := range []int{1, 3} {
		rows, digest := scheduleSortStartFixture(t, count)
		fmt.Printf("C44_SCHEDULE_START_WIRE %d %d %s\n", count, rows, digest)
	}
}

func TestScheduleSortConcurrentBlocked(t *testing.T) {
	e, rows := scheduleSortEngine(1)
	before := scheduleSortStates(rows)
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 128; j++ {
				e.scheduleNext()
			}
		}()
	}
	wg.Wait()
	if got := scheduleSortStates(rows); got != before {
		t.Fatalf("concurrent capacity-blocked state changed: %q", got)
	}
}

func TestScheduleSortAllocationWork(t *testing.T) {
	for _, lane := range []struct {
		name    string
		waiters int
	}{
		{"empty", 0},
		{"single", 1},
		{"multiple", 3},
	} {
		result := testing.Benchmark(func(b *testing.B) {
			e, rows := scheduleSortEngine(lane.waiters)
			before := scheduleSortStates(rows)
			e.scheduleNext()
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				e.scheduleNext()
			}
			b.StopTimer()
			if got := scheduleSortStates(rows); got != before {
				b.Fatalf("benchmark states changed for %s", lane.name)
			}
		})
		fmt.Printf("C44_SCHEDULE_ALLOC %s %d %d\n", lane.name,
			result.AllocsPerOp(), result.AllocedBytesPerOp())
	}
}
