package slim

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"net/url"
	"runtime"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
)

func taskResultFullEngine() *Engine {
	// The existing C35 fixture has realistic archived and a few active
	// statuses. The ordinary full-list path has no tombstone capacity.
	e := pointFilterEngine()
	e.tasks["task-0004"].deleted.Store(false)
	return e
}

func checkTaskResultRefs(t *testing.T, got, refs []*Task) {
	t.Helper()
	if got == nil || len(got) != len(refs) || cap(got) != len(got) {
		t.Fatalf("result length/cap got %d/%d, want %d/%d (nil=%t)",
			len(got), cap(got), len(refs), len(refs), got == nil)
	}
	for i, row := range refs {
		if got[i] == nil || got[i] == row ||
			got[i].ID != row.ID || got[i].Protocol != row.Protocol ||
			got[i].Status != row.Status || !got[i].CreatedAt.Equal(row.CreatedAt) ||
			!got[i].UpdatedAt.Equal(row.UpdatedAt) {
			t.Fatalf("wrong clone identity/order/state at %d: got %v, want %s",
				i, got[i], row.ID)
		}
	}
}

// Actual full archive GetTasksByFilter, not an isolated slice replica.
// Retain the same 2048 live entries and verify every cloned result on
// each of 128 calls. The caller gets its own exact-capacity list and no
// raw live Task pointers, even after replacing a returned entry.
func taskResultFullFixture(t *testing.T) (int, string) {
	t.Helper()
	e := taskResultFullEngine()
	expected := make([]*Task, 0, pointFilterTaskCount)
	for i := pointFilterTaskCount - 1; i >= 0; i-- {
		expected = append(expected, e.tasks[fmt.Sprintf("task-%04d", i)])
	}
	digest := sha256.New()
	for call := 0; call < 128; call++ {
		got := e.GetTasksByFilter(nil)
		checkTaskResultRefs(t, got, expected)
		_, _ = fmt.Fprintf(digest, "%d|%d|%s|%s\n", len(got), cap(got),
			got[0].ID, got[len(got)-1].ID)
		got[0] = nil // The next call must not see a caller list mutation.
	}
	return len(expected) * 128, fmt.Sprintf("%x", digest.Sum(nil))
}

func TestTaskResultSliceFullWork(t *testing.T) {
	rows, digest := taskResultFullFixture(t)
	fmt.Printf("C45_TASK_RESULT_FULL_WIRE %d %s\n", rows, digest)
}

// Sparse/status/deleted selections must still return exactly sized
// backing arrays; a small result must not retain full archive capacity
// merely to save a slice header allocation. Point/empty/dense cases
// verify the same non-nil len/cap and clone isolation contract.
func taskResultControlFixture(t *testing.T) (int, string) {
	t.Helper()
	e := taskResultFullEngine()
	digest := sha256.New()
	type row struct {
		name   string
		engine *Engine
		filter *TaskFilter
		count  int
	}
	deletedEngine := pointFilterEngine()
	cases := []row{
		{"empty-engine", &Engine{}, nil, 0},
		{"point", e, &TaskFilter{IDs: []string{"task-0001"}}, 1},
		{"missing-point", e, &TaskFilter{IDs: []string{"missing"}}, 0},
		{"sparse", e, &TaskFilter{Statuses: []base.Status{base.DownloadStatusPause}}, 2},
		{"none", e, &TaskFilter{Statuses: []base.Status{base.Status("fixture-never")}}, 0},
		{"multi", e, &TaskFilter{IDs: []string{
			"task-0100", "task-0001", "task-0002", "task-0001", "missing",
		}}, 3},
		{"dense", e, &TaskFilter{Statuses: []base.Status{base.DownloadStatusDone}}, 2042},
		{"all-status", e, &TaskFilter{Statuses: []base.Status{
			base.DownloadStatusReady, base.DownloadStatusRunning,
			base.DownloadStatusWait, base.DownloadStatusPause,
			base.DownloadStatusDone, base.DownloadStatusError,
		}}, 2048},
		{"deleted", deletedEngine, nil, 2047},
	}
	rows := 0
	for _, test := range cases {
		// The real selection path is unchanged (including priority/filters)
		// and provides the original independent set of live refs here.
		refs := test.engine.filterTaskRefs(test.filter)
		got := test.engine.GetTasksByFilter(test.filter)
		if len(refs) != test.count {
			t.Fatalf("%s fixture selection %d, want %d", test.name, len(refs), test.count)
		}
		checkTaskResultRefs(t, got, refs)
		want := make([]*Task, 0, len(refs))
		for _, ref := range refs {
			want = append(want, ref.cloneSnapshot())
		}
		if a, b := marshalResult(NewOkResult(got)), marshalResult(NewOkResult(want)); a != b {
			t.Fatalf("%s exact result wire changed", test.name)
		} else {
			_, _ = fmt.Fprintf(digest, "%s|%d|%d|%s\n", test.name, len(got), cap(got), a)
		}
		rows += len(got)
	}
	return rows, fmt.Sprintf("%x", digest.Sum(nil))
}

func TestTaskResultSliceControlWork(t *testing.T) {
	rows, digest := taskResultControlFixture(t)
	fmt.Printf("C45_TASK_RESULT_CONTROL_WIRE %d %s\n", rows, digest)
}

func taskResultFind(t *testing.T, rows []*Task, id string) (int, *Task) {
	t.Helper()
	for i, row := range rows {
		if row != nil && row.ID == id {
			return i, row
		}
	}
	t.Fatalf("missing test row %s", id)
	return -1, nil
}

func taskResultStored(t *testing.T, e *Engine, id string) string {
	t.Helper()
	var row Task
	ok, err := e.storage.Get(bucketTask, id, &row)
	if err != nil || !ok {
		t.Fatalf("missing durable task %s: %v/%v", id, ok, err)
	}
	data, err := json.Marshal(&row)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

// Use the genuine cloneSnapshot and MemStorage serialization path for
// a nested, nontrivial task, and then the real native dispatcher on the
// whole list. Mutating either returned list's pointers, labels, opts,
// progress, error and timestamp must not touch the live or durable row.
func TestTaskResultSliceDispatchAndIsolation(t *testing.T) {
	e := taskResultFullEngine()
	e.storage = NewMemStorage()
	if err := e.storage.Setup([]string{bucketTask, bucketSave, bucketConfig}); err != nil {
		t.Fatal(err)
	}
	id := "task-0100"
	prior := e.tasks[id]
	done := time.Unix(1234, 0).UTC()
	special := eventMetadataTask(id, "Episode 雪.mp4", map[string]string{
		"aw_task_id": "aw_v2_fixture_01",
		"kept":       "original",
	})
	special.CreatedAt, special.UpdatedAt = prior.CreatedAt, done
	special.Protocol, special.Status = "http", base.DownloadStatusDone
	special.Progress = &Progress{Used: 14, Speed: 7, Downloaded: 321}
	special.Error = &TaskError{Code: "fixture", Detail: "original"}
	special.DoneAt = &done
	e.tasks[id] = special
	e.persistTask(special)
	durable := taskResultStored(t, e, id)
	original := marshalResult(NewOkResult(special.cloneSnapshot()))

	full := e.GetTasksByFilter(nil)
	index, first := taskResultFind(t, full, id)
	pointRows := e.GetTasksByFilter(&TaskFilter{IDs: []string{id}})
	if len(pointRows) != 1 {
		t.Fatal("point task missing")
	}
	other := pointRows[0]
	if cap(full) != len(full) || cap(pointRows) != 1 ||
		first == special || other == special || first == other ||
		first.Meta == nil || other.Meta == nil {
		t.Fatal("result slice or task clone not independent")
	}
	first.Progress.Downloaded = 999
	first.Error.Detail = "changed-first"
	first.Meta.Req.Labels["kept"] = "changed-first"
	first.Meta.Opts.Name = "changed-first"
	*first.DoneAt = time.Unix(99999, 0).UTC()
	first.ID = "changed-first"
	full[index] = nil
	if got := marshalResult(NewOkResult(other)); got != original {
		t.Fatal("previous point clone changed when the full-list clone was mutated")
	}
	other.Progress.Speed = 999
	other.Error.Detail = "changed-point"
	other.Meta.Req.Labels["new"] = "changed-point"
	other.Meta.Opts.Name = "changed-point"
	*other.DoneAt = time.Unix(99998, 0).UTC()
	pointRows[0] = nil

	for _, filter := range []*TaskFilter{nil, &TaskFilter{IDs: []string{id}}} {
		rows := e.GetTasksByFilter(filter)
		_, fresh := taskResultFind(t, rows, id)
		if got := marshalResult(NewOkResult(fresh)); got != original {
			t.Fatal("live row changed through a previously returned snapshot")
		}
	}
	if got := taskResultStored(t, e, id); got != durable {
		t.Fatal("durable row changed through a previously returned snapshot")
	}

	// Full list, sparse status, point, multi-ID and empty selection from
	// the actual native dispatcher; exact bytes including full task
	// snapshots and field order, with the stock fresh-array algorithm as
	// the independent expected wire. No server or real storage opened.
	installDispatchFixture(t, e)
	digest := sha256.New()
	queries := []string{"", "status=pause", "id=task-0100",
		"id=task-0100&id=task-0001&id=task-0100&id=missing", "status=fixture-never"}
	checkDispatch := func(query string) {
		t.Helper()
		values, err := url.ParseQuery(query)
		if err != nil {
			t.Fatal(err)
		}
		refs := e.filterTaskRefs(taskFilterFromQuery(values))
		want := make([]*Task, 0, len(refs))
		for _, task := range refs {
			want = append(want, task.cloneSnapshot())
		}
		dispatchCheck(t, digest, "GET", "/api/v1/tasks", query, "",
			marshalResult(NewOkResult(want)))
	}
	for _, query := range queries {
		checkDispatch(query)
	}
	// A deleted row forces the sparse backing path even without a filter.
	e.tasks["task-0004"].deleted.Store(true)
	checkDispatch("")
	fmt.Printf("C45_TASK_RESULT_DISPATCH_WIRE %d %x\n", len(queries)+1, digest.Sum(nil))
}

func TestTaskResultSliceConcurrent(t *testing.T) {
	task := eventMetadataTask("coherent", "a", map[string]string{"generation": "A"})
	task.Progress = &Progress{Downloaded: 1}
	task.Status = base.DownloadStatusPause
	task.CreatedAt = time.Unix(2, 0).UTC()
	other := &Task{ID: "other", CreatedAt: time.Unix(1, 0).UTC()}
	e := &Engine{tasks: map[string]*Task{task.ID: task, other.ID: other}}

	start, done := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(done)
		<-start
		for i := 0; i < 512; i++ {
			task.statusMu.Lock()
			if i%2 == 0 {
				task.Status = base.DownloadStatusRunning
				task.Progress.Downloaded = 2
				task.Meta.Opts.Name = "b"
				task.Meta.Req.Labels["generation"] = "B"
			} else {
				task.Status = base.DownloadStatusPause
				task.Progress.Downloaded = 1
				task.Meta.Opts.Name = "a"
				task.Meta.Req.Labels["generation"] = "A"
			}
			task.statusMu.Unlock()
			runtime.Gosched()
		}
	}()
	close(start)
	defer func() { <-done }()
	var retained []*Task
	for i := 0; i < 512; i++ {
		rows := e.GetTasksByFilter(nil)
		if len(rows) != 2 || cap(rows) != 2 || rows[0] == task ||
			rows[1] == other || rows[0].ID != task.ID || rows[1].ID != other.ID {
			t.Fatal("concurrent list lost order or clone isolation")
		}
		retained = append(retained, rows[0])
		runtime.Gosched()
	}
	<-done
	for _, row := range retained {
		if row.Progress == nil || row.Meta == nil || row.Meta.Req == nil ||
			row.Meta.Opts == nil {
			t.Fatal("concurrent clone lost fields")
		}
		a := row.Status == base.DownloadStatusPause && row.Progress.Downloaded == 1 &&
			row.Meta.Opts.Name == "a" && row.Meta.Req.Labels["generation"] == "A"
		b := row.Status == base.DownloadStatusRunning && row.Progress.Downloaded == 2 &&
			row.Meta.Opts.Name == "b" && row.Meta.Req.Labels["generation"] == "B"
		if !a && !b {
			t.Fatalf("incoherent retained snapshot %v", row)
		}
	}
	fmt.Printf("C45_TASK_RESULT_CONCURRENT %d\n", len(retained))
}

var taskResultSliceAllocationSink []*Task

func TestTaskResultSliceAllocationWork(t *testing.T) {
	for _, lane := range []struct {
		name    string
		filter  *TaskFilter
		deleted bool
	}{
		{name: "full"},
		{name: "point", filter: &TaskFilter{IDs: []string{"task-0001"}}},
		{name: "sparse", filter: &TaskFilter{Statuses: []base.Status{base.DownloadStatusPause}}},
		{name: "none", filter: &TaskFilter{Statuses: []base.Status{base.Status("fixture-never")}}},
		{name: "multi", filter: &TaskFilter{IDs: []string{"task-0001", "task-0002", "task-0100", "task-0001"}}},
		{name: "deleted-full", deleted: true},
	} {
		result := testing.Benchmark(func(b *testing.B) {
			e := taskResultFullEngine()
			if lane.deleted {
				e.tasks["task-0004"].deleted.Store(true)
			}
			expected := len(e.filterTaskRefs(lane.filter))
			taskResultSliceAllocationSink = e.GetTasksByFilter(lane.filter)
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				taskResultSliceAllocationSink = e.GetTasksByFilter(lane.filter)
			}
			b.StopTimer()
			if taskResultSliceAllocationSink == nil ||
				len(taskResultSliceAllocationSink) != expected ||
				cap(taskResultSliceAllocationSink) != expected {
				b.Fatalf("wrong benchmark output shape for %s", lane.name)
			}
		})
		fmt.Printf("C45_TASK_RESULT_ALLOC %s %d %d\n", lane.name, result.AllocsPerOp(), result.AllocedBytesPerOp())
	}
	// Do not retain the benchmark's final archive in the rest of the suite.
	taskResultSliceAllocationSink = nil
}
