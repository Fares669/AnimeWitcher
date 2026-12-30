package slim

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
)

const pointFilterTaskCount = 2048

func pointFilterEngine() *Engine {
	engine := &Engine{tasks: make(map[string]*Task, pointFilterTaskCount)}
	statuses := []base.Status{
		base.DownloadStatusDone, base.DownloadStatusPause,
		base.DownloadStatusWait, base.DownloadStatusRunning,
	}
	for i := 0; i < pointFilterTaskCount; i++ {
		id := fmt.Sprintf("task-%04d", i)
		// A large finished archive and a handful of current rows, rather
		// than thousands of simultaneous downloads.
		var status base.Status = base.DownloadStatusDone
		if i < len(statuses) || i >= pointFilterTaskCount-len(statuses) {
			status = statuses[i%len(statuses)]
		}
		engine.tasks[id] = &Task{
			ID: id, Status: status,
			CreatedAt: time.Unix(int64(i+1), 0).UTC(),
		}
	}
	engine.tasks["task-0004"].deleted.Store(true)
	return engine
}

type pointFilterCase struct {
	filter *TaskFilter
	want   string
}

func pointFilterCases() []pointFilterCase {
	return []pointFilterCase{
		{&TaskFilter{IDs: []string{"task-0000"}}, "task-0000"},
		{&TaskFilter{IDs: []string{"missing"}}, ""},
		{&TaskFilter{IDs: []string{"task-0004"}}, ""},
		{&TaskFilter{IDs: []string{"task-0001"}, Statuses: []base.Status{base.DownloadStatusPause}}, "task-0001"},
		{&TaskFilter{IDs: []string{"task-0002"}, Statuses: []base.Status{base.DownloadStatusRunning}}, ""},
		{&TaskFilter{IDs: []string{"task-0003"}, NotStatuses: []base.Status{base.DownloadStatusRunning}}, ""},
		{&TaskFilter{
			IDs:         []string{"task-0002"},
			Statuses:    []base.Status{base.DownloadStatusWait},
			NotStatuses: []base.Status{base.DownloadStatusDone},
		}, "task-0002"},
		{&TaskFilter{IDs: []string{""}}, ""},
	}
}

func assertPointFilterRefs(t *testing.T, engine *Engine, filter *TaskFilter, want string) []*Task {
	t.Helper()
	refs := engine.filterTaskRefs(filter)
	if refs == nil {
		t.Fatal("filter returned a nil rather than non-nil empty slice")
	}
	if want == "" {
		if len(refs) != 0 {
			t.Fatalf("got %d refs for an empty result", len(refs))
		}
	} else if len(refs) != 1 || refs[0] != engine.tasks[want] {
		t.Fatalf("wrong task selected, want %s, refs=%v", want, refs)
	}
	return refs
}

// Actual source-work witness: one call to the production single-task
// selection path for each of 512 queries against an unchanged 2048-row map.
func pointFilterWorkFixture(t *testing.T) []string {
	t.Helper()
	engine := pointFilterEngine()
	cases := pointFilterCases()
	trace := make([]string, 0, 512)
	for i := 0; i < 64; i++ {
		for _, row := range cases {
			refs := assertPointFilterRefs(t, engine, row.filter, row.want)
			if len(refs) == 0 {
				trace = append(trace, "<empty>")
			} else {
				trace = append(trace, refs[0].ID+"|"+string(refs[0].Status))
			}
		}
	}
	if len(trace) != 512 {
		t.Fatalf("got %d queries, want 512", len(trace))
	}
	return trace
}

func pointFilterDigest(trace []string) [32]byte {
	return sha256.Sum256([]byte(strings.Join(trace, "\n")))
}

func TestTaskPointFilterWireWork(t *testing.T) {
	trace := pointFilterWorkFixture(t)
	fmt.Printf("C35_FILTER_TRACE %d %x\n", len(trace), pointFilterDigest(trace))

	// Use the real filtered-list snapshot and wire serializer as used by
	// Dispatch, without initializing or exposing an actual service.
	engine := pointFilterEngine()
	var wire []string
	for _, row := range pointFilterCases() {
		payload := marshalResult(NewOkResult(engine.GetTasksByFilter(row.filter)))
		var result Result[[]*Task]
		if err := json.Unmarshal([]byte(payload), &result); err != nil {
			t.Fatal(err)
		}
		if result.Code != CodeOk || result.Msg != "" || result.Data == nil {
			t.Fatalf("unexpected wire response: %s", payload)
		}
		if row.want == "" {
			if len(result.Data) != 0 {
				t.Fatalf("wire should contain an empty array: %s", payload)
			}
		} else {
			want := engine.tasks[row.want]
			if len(result.Data) != 1 || result.Data[0] == nil || result.Data[0].ID != want.ID ||
				result.Data[0].Status != want.Status ||
				!result.Data[0].CreatedAt.Equal(want.CreatedAt) {
				t.Fatalf("wrong wire task: %s", payload)
			}
		}
		wire = append(wire, payload)
	}
	fmt.Printf("C35_FILTER_LIST_WIRE %d %x\n", len(wire), pointFilterDigest(wire))
}

func TestTaskPointFilterFiltersAndFreshness(t *testing.T) {
	engine := pointFilterEngine()
	var expectedAll []*Task
	for i := pointFilterTaskCount - 1; i >= 0; i-- {
		id := fmt.Sprintf("task-%04d", i)
		if id != "task-0004" {
			expectedAll = append(expectedAll, engine.tasks[id])
		}
	}
	checkOrder := func(got, want []*Task) {
		t.Helper()
		if got == nil || len(got) != len(want) {
			t.Fatalf("order length: got %d want %d", len(got), len(want))
		}
		for i := range want {
			if got[i] != want[i] {
				t.Fatalf("order differs at %d: got %s want %s", i, got[i].ID, want[i].ID)
			}
		}
	}
	checkOrder(engine.filterTaskRefs(nil), expectedAll)
	checkOrder(engine.filterTaskRefs(&TaskFilter{}), expectedAll)
	checkOrder(engine.filterTaskRefs(&TaskFilter{IDs: []string{}}), expectedAll)

	var paused []*Task
	for _, task := range expectedAll {
		if task.Status == base.DownloadStatusPause {
			paused = append(paused, task)
		}
	}
	checkOrder(engine.filterTaskRefs(&TaskFilter{
		Statuses:    []base.Status{base.DownloadStatusPause, base.DownloadStatusRunning},
		NotStatuses: []base.Status{base.DownloadStatusRunning},
	}), paused)

	// The old multi-ID scan and ordering remain intact, including repeated
	// IDs, a missing ID, a deleted task, and status include/exclude conflict.
	checkOrder(engine.filterTaskRefs(&TaskFilter{
		IDs: []string{"task-0001", "task-0100", "task-0001", "missing", "task-0004", "task-0002"},
	}), []*Task{engine.tasks["task-0100"], engine.tasks["task-0002"], engine.tasks["task-0001"]})
	checkOrder(engine.filterTaskRefs(&TaskFilter{
		IDs:         []string{"task-0003", "task-0002", "task-0001", "task-0001"},
		Statuses:    []base.Status{base.DownloadStatusRunning, base.DownloadStatusWait},
		NotStatuses: []base.Status{base.DownloadStatusRunning},
	}), []*Task{engine.tasks["task-0002"]})
	assertPointFilterRefs(t, engine, &TaskFilter{
		IDs: []string{"task-0001"}, Statuses: []base.Status{base.DownloadStatusPause},
		NotStatuses: []base.Status{base.DownloadStatusPause},
	}, "")

	// Replace a task with the same key and change live status/deletion under
	// the real locks. The result must use neither an old reference nor a
	// remembered status decision.
	filter := &TaskFilter{IDs: []string{"task-0001"}, Statuses: []base.Status{base.DownloadStatusPause}}
	old := assertPointFilterRefs(t, engine, filter, "task-0001")[0]
	replacement := &Task{ID: old.ID, Status: base.DownloadStatusWait, CreatedAt: old.CreatedAt.Add(time.Second)}
	engine.tasksMu.Lock()
	old.deleted.Store(true)
	engine.tasks[old.ID] = replacement
	engine.tasksMu.Unlock()
	assertPointFilterRefs(t, engine, filter, "")
	replacement.statusMu.Lock()
	replacement.Status = base.DownloadStatusPause
	replacement.statusMu.Unlock()
	if got := assertPointFilterRefs(t, engine, filter, replacement.ID)[0]; got != replacement {
		t.Fatal("reused an obsolete task")
	}
	replacement.deleted.Store(true)
	assertPointFilterRefs(t, engine, filter, "")
	engine.tasksMu.Lock()
	delete(engine.tasks, replacement.ID)
	engine.tasksMu.Unlock()
	assertPointFilterRefs(t, engine, filter, "")
	if refs := (&Engine{}).filterTaskRefs(filter); refs == nil || len(refs) != 0 {
		t.Fatalf("empty engine returned %v", refs)
	}
}

func TestTaskPointFilterConcurrent(t *testing.T) {
	first := &Task{ID: "point", Status: base.DownloadStatusPause}
	second := &Task{ID: "point", Status: base.DownloadStatusWait}
	engine := &Engine{tasks: map[string]*Task{"point": first}}
	filter := &TaskFilter{IDs: []string{"point"}, Statuses: []base.Status{base.DownloadStatusPause}}
	const count = 1024
	start := make(chan struct{})
	var wg sync.WaitGroup
	wg.Add(2)
	go func() {
		defer wg.Done()
		<-start
		for i := 0; i < count; i++ {
			engine.tasksMu.Lock()
			switch i % 3 {
			case 0:
				engine.tasks["point"] = first
			case 1:
				engine.tasks["point"] = second
			default:
				delete(engine.tasks, "point")
			}
			engine.tasksMu.Unlock()
			runtime.Gosched()
		}
	}()
	go func() {
		defer wg.Done()
		<-start
		for i := 0; i < count; i++ {
			task := first
			if i%2 != 0 {
				task = second
			}
			// Mutate independently of tasksMu, as real task status changes
			// do. The race detector verifies the target statusMu is used.
			task.statusMu.Lock()
			if task.Status == base.DownloadStatusPause {
				task.Status = base.DownloadStatusWait
			} else {
				task.Status = base.DownloadStatusPause
			}
			task.statusMu.Unlock()
			task.deleted.Store(i%4 == 0)
			runtime.Gosched()
		}
	}()
	close(start)
	invalid := 0
	for i := 0; i < count; i++ {
		refs := engine.filterTaskRefs(filter)
		// Status may legitimately change after selection returns. Only
		// inspect immutable identity here; deterministic freshness above
		// tests the exact status/deletion outcome when held stable.
		if refs == nil || len(refs) > 1 ||
			(len(refs) == 1 && (refs[0] != first && refs[0] != second || refs[0].ID != "point")) {
			invalid++
		}
		runtime.Gosched()
	}
	wg.Wait()
	if invalid != 0 {
		t.Fatalf("invalid point selection %d times", invalid)
	}
}

func TestTaskPointFilterActions(t *testing.T) {
	// Isolated real engine state with in-memory storage only. The synthetic
	// running row occupies capacity, so Continue cannot start a fetcher.
	// Delete is explicitly force=false (never a filesystem removal).
	storage := NewMemStorage()
	if err := storage.Setup([]string{bucketTask, bucketSave}); err != nil {
		t.Fatal(err)
	}
	target := &Task{ID: "target", Status: base.DownloadStatusReady}
	other := &Task{ID: "other", Status: base.DownloadStatusRunning}
	config := &base.DownloaderStoreConfig{}
	config.MaxRunning = 1
	engine := &Engine{
		tasks:   map[string]*Task{"target": target, "other": other},
		config:  config,
		storage: storage,
	}
	var wire []string
	engine.SubscribeTaskEvents(AllTaskEventMask, func(payload string) {
		wire = append(wire, payload)
	})

	if err := engine.Pause(&TaskFilter{IDs: []string{"target"}, Statuses: []base.Status{base.DownloadStatusDone}}); err != nil {
		t.Fatal(err)
	}
	if err := engine.Continue(&TaskFilter{IDs: []string{"missing"}}); err != nil {
		t.Fatal(err)
	}
	if err := engine.Delete(&TaskFilter{IDs: []string{"target"}, Statuses: []base.Status{base.DownloadStatusDone}}, false); err != nil {
		t.Fatal(err)
	}
	if target.Status != base.DownloadStatusReady || target.runGeneration != 0 || len(wire) != 0 {
		t.Fatal("a rejected point selection performed an action")
	}

	if err := engine.Pause(&TaskFilter{IDs: []string{"target"}, Statuses: []base.Status{base.DownloadStatusReady}}); err != nil {
		t.Fatal(err)
	}
	if target.Status != base.DownloadStatusPause || target.runGeneration != 1 || len(wire) != 1 {
		t.Fatal("wrong pause action")
	}
	var saved Task
	if ok, err := storage.Get(bucketTask, "target", &saved); !ok || err != nil || saved.Status != base.DownloadStatusPause {
		t.Fatalf("pause was not persisted in the isolated store: found=%t status=%s err=%v", ok, saved.Status, err)
	}

	if err := engine.Continue(&TaskFilter{IDs: []string{"target"}, Statuses: []base.Status{base.DownloadStatusPause}}); err != nil {
		t.Fatal(err)
	}
	if target.Status != base.DownloadStatusWait || target.runGeneration != 1 || len(wire) != 1 ||
		target.fetcher != nil || target.stopTick != nil || target.tickDone != nil {
		t.Fatal("continue did not preserve the held capacity")
	}
	if ok, err := storage.Get(bucketTask, "target", &saved); !ok || err != nil || saved.Status != base.DownloadStatusWait {
		t.Fatalf("queue was not persisted in the isolated store: found=%t status=%s err=%v", ok, saved.Status, err)
	}

	if err := engine.Delete(&TaskFilter{IDs: []string{"target"}, NotStatuses: []base.Status{base.DownloadStatusRunning}}, false); err != nil {
		t.Fatal(err)
	}
	if engine.GetTaskRef("target") != nil || !target.deleted.Load() || target.runGeneration != 2 {
		t.Fatal("wrong in-memory deletion")
	}
	if ok, err := storage.Get(bucketTask, "target", &saved); ok || err != nil {
		t.Fatalf("obsolete isolated record: found=%t err=%v", ok, err)
	}
	if engine.GetTaskRef("other") != other || other.Status != base.DownloadStatusRunning ||
		other.runGeneration != 0 || other.deleted.Load() || other.fetcher != nil {
		t.Fatal("point action affected another task")
	}
	want := []string{
		`{"type":"task.pause","taskId":"target"}`,
		`{"type":"task.delete","taskId":"target"}`,
	}
	if len(wire) != len(want) {
		t.Fatalf("got %d event callbacks, want %d", len(wire), len(want))
	}
	for i := range want {
		if wire[i] != want[i] {
			t.Fatalf("callback %d: got %s, want %s", i, wire[i], want[i])
		}
	}
	fmt.Printf("C35_FILTER_ACTION_WIRE %d %x\n", len(wire), pointFilterDigest(wire))
}

var pointFilterAllocationSink []*Task

func TestTaskPointFilterAllocationWork(t *testing.T) {
	engine := pointFilterEngine()
	for _, row := range []struct {
		name   string
		filter *TaskFilter
		want   int
	}{
		{"hit", &TaskFilter{IDs: []string{"task-0001"}}, 1},
		{"miss", &TaskFilter{IDs: []string{"missing"}}, 0},
	} {
		// Actual Go allocator measurements with no counters installed.
		// Exclude fixture construction and keep the selected slice live in
		// a sink. B/op and allocations apply only to the selector.
		result := testing.Benchmark(func(b *testing.B) {
			b.ReportAllocs()
			for i := 0; i < b.N; i++ {
				pointFilterAllocationSink = engine.filterTaskRefs(row.filter)
			}
		})
		if pointFilterAllocationSink == nil || len(pointFilterAllocationSink) != row.want {
			t.Fatalf("unexpected benchmark selection for %s", row.name)
		}
		fmt.Printf("C35_FILTER_ALLOC %s %d %d\n", row.name, result.AllocsPerOp(), result.AllocedBytesPerOp())
	}
}
