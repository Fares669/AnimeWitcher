package slim

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"hash"
	"net/url"
	"runtime"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/pkg/base"
)

// This fixture exercises the real native dispatcher without starting
// Gopeed, a fetcher, a socket, or a disk-backed store. Never replace an
// already-running engine. The focused native suite runs serially.
func installDispatchFixture(t *testing.T, engine *Engine) {
	t.Helper()
	runtimeMu.Lock()
	if activeEng != nil {
		runtimeMu.Unlock()
		t.Fatal("dispatch fixture requires an inactive engine")
	}
	activeEng = engine
	runtimeMu.Unlock()
	t.Cleanup(func() {
		runtimeMu.Lock()
		activeEng = nil
		runtimeMu.Unlock()
	})
}

func dispatchEngineFixture() *Engine {
	ids := []string{"plain", "escaped/slash", "雪 space+%", "plus+literal"}
	statuses := []base.Status{
		base.DownloadStatusRunning, base.DownloadStatusPause,
		base.DownloadStatusDone, base.DownloadStatusWait,
	}
	engine := &Engine{
		tasks:  make(map[string]*Task),
		config: &base.DownloaderStoreConfig{},
	}
	for i, id := range ids {
		n := int64(i + 1)
		engine.tasks[id] = &Task{
			ID: id, Status: statuses[i], CreatedAt: time.Unix(n, 0).UTC(),
			Progress: &Progress{Used: 123*n, Speed: 7*n, Downloaded: 11*n,
				UploadSpeed: 2*n, Uploaded: 3*n},
		}
	}
	return engine
}

func dispatchExpectedStatus(task *Task) string {
	p := task.Progress
	return marshalResult(NewOkResult(&TaskRuntimeStatus{
		Status: task.Status, Used: p.Used, Speed: p.Speed, Downloaded: p.Downloaded,
		UploadSpeed: p.UploadSpeed, Uploaded: p.Uploaded, Files: []FileRuntimeStatus{},
	}))
}

func dispatchCheck(t *testing.T, digest hash.Hash, method, path, query, body, want string) {
	t.Helper()
	got := Dispatch(method, path, query, body)
	if got != want {
		t.Fatalf("%s %q query=%q: got %s, want %s", method, path, query, got, want)
	}
	_, _ = fmt.Fprintln(digest, got)
}

const dispatchWorkCount = 4096

func dispatchStatusWorkFixture(t *testing.T) (int, string) {
	t.Helper()
	engine := dispatchEngineFixture()
	installDispatchFixture(t, engine)
	digest := sha256.New()
	rows := []struct {
		id, path string
	}{
		{"plain", "/api/v1/tasks/plain/status"},
		{"escaped/slash", "/api/v1/tasks/escaped%2Fslash/status"},
		{"雪 space+%", "/api/v1/tasks/%E9%9B%AA%20space%2B%25/status"},
		{"plus+literal", "/api/v1/tasks/plus+literal/status"},
	}
	wants := make([]string, len(rows))
	for i, row := range rows {
		wants[i] = dispatchExpectedStatus(engine.tasks[row.id])
	}
	for i := 0; i < dispatchWorkCount; i++ {
		index := i % len(rows)
		dispatchCheck(t, digest, "GET", rows[index].path, "", "", wants[index])
	}
	return dispatchWorkCount, fmt.Sprintf("%x", digest.Sum(nil))
}

func TestDispatchStatusWork(t *testing.T) {
	count, digest := dispatchStatusWorkFixture(t)
	fmt.Printf("C38_DISPATCH_STATUS_WIRE %d %s\n", count, digest)
}

func TestDispatchRouteParity(t *testing.T) {
	digest := sha256.New()
	count := 0
	expect := func(method, path, query, body, want string) {
		t.Helper()
		dispatchCheck(t, digest, method, path, query, body, want)
		count++
	}
	// The inactive-engine check retains priority even for malformed input.
	expect("POST", "/api/v1/tasks/%GG/status/extra", "%", "{",
		marshalResult(NewErrorResult("engine is not running")))
	engine := dispatchEngineFixture()
	installDispatchFixture(t, engine)
	plain, slash := engine.tasks["plain"], engine.tasks["escaped/slash"]
	unicode, plus := engine.tasks["雪 space+%"], engine.tasks["plus+literal"]
	expectedTask := func(task *Task) string { return marshalResult(NewOkResult(task.cloneSnapshot())) }
	badID := marshalResult(NewErrorResult("param invalid: id", CodeInvalidParam))
	notFound := marshalResult(NewErrorResult("task not found", CodeTaskNotFound))
	routeNotFound := func(method, path string) string {
		return marshalResult(NewErrorResult(
			"route not found: "+strings.ToUpper(strings.TrimSpace(method))+" "+strings.TrimSpace(path),
			CodeInvalidParam,
		))
	}
	expect(" get \n", " /api/v1/tasks/plain/status \t", "", "", dispatchExpectedStatus(plain))
	expect("GET", "/api/v1/tasks/escaped%2fslash/status", "", "", dispatchExpectedStatus(slash))
	expect("GET", "/api/v1/tasks/%E9%9B%AA%20space%2B%25/status", "", "", dispatchExpectedStatus(unicode))
	expect("GET", "/api/v1/tasks/plus+literal/status", "", "", dispatchExpectedStatus(plus))
	expect("GET", "/api/v1/tasks/plus%2Bliteral/status", "", "", dispatchExpectedStatus(plus))
	expect("GET", "/api/v1/tasks/plain", "", "", expectedTask(plain))
	expect("GET", "/api/v1/tasks/escaped%2Fslash", "", "", expectedTask(slash))
	expect("GET", "/api/v1/tasks/%E9%9B%AA%20space%2B%25", "", "", expectedTask(unicode))
	expect("GET", "/api/v1/tasks/plus+literal", "", "", expectedTask(plus))
	expect("GET", "/api/v1/tasks/plain/status", "id=ignored&bad=%", "{", dispatchExpectedStatus(plain))
	expect("GET", "/api/v1/tasks/missing", "", "", notFound)
	expect("GET", "/api/v1/tasks/missing/status", "", "", notFound)
	expect("GET", "/api/v1/tasks/%00/status", "", "", notFound)
	expect("GET", "/api/v1/tasks/%20/status", "", "", notFound)
	expect("PATCH", "/api/v1/tasks/missing", "", "{}", notFound)

	for _, row := range []struct{ method, path string }{
		{"GET", "/api/v1/tasks/"},
		{"GET", "/api/v1/tasks//status"},
		{"POST", "/api/v1/tasks/%GG/status/extra"},
		{"PUT", "/api/v1/tasks/%2"},
		{"GET", "/api/v1/tasks/%/"},
	} {
		expect(row.method, row.path, "", "", badID)
	}

	for _, row := range []struct{ method, path string }{
		{"GET", "/api/v1/tasks/plain/"},
		{"GET", "/api/v1/tasks/plain/status/extra"},
		{"GET", "/api/v1/tasks/plain/status/"},
		{"GET", "/api/v1/tasks/plain//status"},
		{"GET", "/api/v1/tasks/escaped/slash/status"},
		{"GET", "/api/v1/tasks/escaped/slash"},
		{"GET", "/api/v1/tasks/plain/status%2F"},
		{"GET", "/api/v1/tasks/plain/status?x=y"},
		{"POST", "/api/v1/tasks/plain/status"},
		{"GET", "/api/v1/tasks/plain/continue"},
		{"GET", "/api/v1/tasks/plain/pause/extra"},
		{"PUT", "/api/v1/tasks/plain/unknown"},
		{"POST", "/api/v1/tasks/plain"},
		{"GET", "/api/v1/task/plain/status"},
		{"GET", "/API/V1/tasks/plain/status"},
	} {
		expect(row.method, row.path, "", "{", routeNotFound(row.method, row.path))
	}

	// Every query consumer uses nil-safe reads. Nonempty malformed queries
	// retain the same successfully parsed values rather than silently
	// dropping or changing their filters.
	expectList := func(query string, ids []string) {
		t.Helper()
		wire := Dispatch("GET", "/api/v1/tasks", query, "")
		var result Result[[]*Task]
		if err := json.Unmarshal([]byte(wire), &result); err != nil {
			t.Fatal(err)
		}
		if result.Code != CodeOk || result.Msg != "" || result.Data == nil || len(result.Data) != len(ids) {
			t.Fatalf("query %q returned unexpected list: %s", query, wire)
		}
		for i, id := range ids {
			if result.Data[i] == nil || result.Data[i].ID != id ||
				result.Data[i].Status != engine.tasks[id].Status {
				t.Fatalf("query %q at %d: %s, want %s", query, i, wire, id)
			}
		}
		_, _ = fmt.Fprintln(digest, wire)
		count++
	}
	all := []string{"plus+literal", "雪 space+%", "escaped/slash", "plain"}
	expectList("", all)
	expectList("&", all)
	expectList("id=plain&id=escaped%2Fslash&id=plain", []string{"escaped/slash", "plain"})
	expectList("id=plain&bad=%&id=escaped%2Fslash", []string{"escaped/slash", "plain"})
	expectList("id=plain&bad=semi;colon&id=escaped%2Fslash", []string{"escaped/slash", "plain"})
	expectList("id=plus%2Bliteral", []string{"plus+literal"})
	expectList("id="+url.QueryEscape("雪 space+%"), []string{"雪 space+%"})
	expectList("id=", []string{})
	expectList("id=%GG", all)
	expectList("status="+url.QueryEscape(string(base.DownloadStatusPause))+
		"&status="+url.QueryEscape(string(base.DownloadStatusRunning))+
		"&notStatus="+url.QueryEscape(string(base.DownloadStatusRunning)), []string{"escaped/slash"})
	expectList("id=plain&status="+url.QueryEscape(string(base.DownloadStatusDone)), []string{})

	// Malformed/empty bodies reach the same route-specific validation.
	// No fixture request can start a real download or make an external call.
	expect("POST", "/api/v1/tasks", "", "{}", marshalResult(NewErrorResult("param invalid: req", CodeInvalidParam)))
	expect("POST", "/api/v1/tasks/batch", "", "{}", marshalResult(NewErrorResult("param invalid: reqs", CodeInvalidParam)))
	for _, row := range []struct{ method, path string }{
		{"POST", "/api/v1/tasks"},
		{"POST", "/api/v1/tasks/batch"},
		{"PATCH", "/api/v1/tasks/plain"},
		{"PUT", "/api/v1/config"},
	} {
		// Use the actual Go JSON parser for the same malformed input to
		// avoid tying the fixture to a Go version-specific error spelling.
		var dummy any
		err := json.Unmarshal([]byte("{"), &dummy)
		if err == nil {
			t.Fatal("malformed JSON unexpectedly parsed")
		}
		expect(row.method, row.path, "", "{",
			marshalResult(NewErrorResult(err.Error(), CodeInvalidParam)))
	}
	expect("GET", "/api/v1/config", "", "", marshalResult(NewOkResult(engine.GetConfig())))
	fmt.Printf("C38_DISPATCH_ROUTE_WIRE %d %x\n", count, digest.Sum(nil))
}

func TestDispatchActionParity(t *testing.T) {
	// Actual native actions on a separate in-memory engine. Another
	// synthetic running task holds capacity: continue only queues. No
	// fetcher/network, no force=true or filesystem removal.
	storage := NewMemStorage()
	if err := storage.Setup([]string{bucketTask, bucketSave, bucketConfig}); err != nil {
		t.Fatal(err)
	}
	target := &Task{ID: "target", Status: base.DownloadStatusReady}
	second := &Task{ID: "second", Status: base.DownloadStatusReady}
	other := &Task{ID: "other", Status: base.DownloadStatusRunning}
	config := &base.DownloaderStoreConfig{}
	config.MaxRunning = 1
	engine := &Engine{
		tasks:   map[string]*Task{"target": target, "second": second, "other": other},
		config:  config,
		storage: storage,
	}
	installDispatchFixture(t, engine)
	digest := sha256.New()
	count := 0
	var events []string
	engine.SubscribeTaskEvents(AllTaskEventMask, func(payload string) { events = append(events, payload) })
	ok := marshalResult(NewNilResult())
	perform := func(method, path, query string) {
		t.Helper()
		dispatchCheck(t, digest, method, path, query, "", ok)
		count++
	}
	checkPersisted := func(task *Task, want base.Status) {
		t.Helper()
		var record Task
		ok, err := storage.Get(bucketTask, task.ID, &record)
		if !ok || err != nil || task.Status != want || record.Status != want ||
			task.fetcher != nil || task.stopTick != nil || task.tickDone != nil {
			t.Fatalf("wrong isolated action for %s: found=%t status=%s saved=%s err=%v", task.ID, ok, task.Status, record.Status, err)
		}
	}

	perform("PUT", "/api/v1/tasks/target/pause", "")
	checkPersisted(target, base.DownloadStatusPause)
	perform("PUT", "/api/v1/tasks/target/continue", "")
	checkPersisted(target, base.DownloadStatusWait)
	perform("DELETE", "/api/v1/tasks/target", "") // absent force remains false
	perform("PUT", "/api/v1/tasks/pause", "id=second&bad=%")
	checkPersisted(second, base.DownloadStatusPause)
	perform("PUT", "/api/v1/tasks/continue", "id=second")
	checkPersisted(second, base.DownloadStatusWait)
	perform("DELETE", "/api/v1/tasks", "id=second&force=false&bad=%")
	perform("DELETE", "/api/v1/tasks/missing", "force=false")
	for _, task := range []*Task{target, second} {
		var record Task
		if ok, err := storage.Get(bucketTask, task.ID, &record); ok || err != nil ||
			engine.GetTaskRef(task.ID) != nil || !task.deleted.Load() || task.runGeneration != 2 {
			t.Fatalf("wrong isolated deletion: id=%s found=%t err=%v", task.ID, ok, err)
		}
	}
	if engine.GetTaskRef(other.ID) != other || other.Status != base.DownloadStatusRunning ||
		other.runGeneration != 0 || other.deleted.Load() {
		t.Fatal("unselected task was affected")
	}
	wantEvents := []string{
		`{"type":"task.pause","taskId":"target"}`,
		`{"type":"task.delete","taskId":"target"}`,
		`{"type":"task.pause","taskId":"second"}`,
		`{"type":"task.delete","taskId":"second"}`,
	}
	if len(events) != len(wantEvents) {
		t.Fatalf("got %d events, want %d", len(events), len(wantEvents))
	}
	for i, want := range wantEvents {
		if events[i] != want {
			t.Fatalf("event %d: got %s, want %s", i, events[i], want)
		}
		_, _ = fmt.Fprintln(digest, events[i])
		count++
	}
	fmt.Printf("C38_DISPATCH_ACTION_WIRE %d %x\n", count, digest.Sum(nil))
}

func TestDispatchConcurrentStatus(t *testing.T) {
	task := &Task{ID: "point", Status: base.DownloadStatusRunning, Progress: &Progress{}}
	engine := &Engine{tasks: map[string]*Task{task.ID: task}}
	installDispatchFixture(t, engine)
	const count = 1024
	start := make(chan struct{})
	var wait sync.WaitGroup
	wait.Add(1)
	go func() {
		defer wait.Done()
		<-start
		for i := int64(1); i <= count; i++ {
			task.statusMu.Lock()
			task.Progress.Downloaded = i
			task.Progress.Speed = 2 * i
			task.Progress.Used = 3 * i
			task.statusMu.Unlock()
			runtime.Gosched()
		}
	}()
	close(start)
	var previous int64
	for i := 0; i < count; i++ {
		wire := Dispatch("GET", "/api/v1/tasks/point/status", "", "")
		var result Result[*TaskRuntimeStatus]
		if err := json.Unmarshal([]byte(wire), &result); err != nil || result.Code != CodeOk || result.Data == nil {
			t.Errorf("unexpected concurrent response: %s err=%v", wire, err)
			continue
		}
		s := result.Data
		if s.Downloaded < previous || s.Downloaded > count ||
			s.Speed != 2*s.Downloaded || s.Used != 3*s.Downloaded {
			t.Errorf("incoherent concurrent status: %+v", s)
		}
		previous = s.Downloaded
		runtime.Gosched()
	}
	wait.Wait()
	if task.Progress.Downloaded != count {
		t.Fatal("lost a native status update")
	}
}

var dispatchAllocationSink string

func TestDispatchAllocationWork(t *testing.T) {
	engine := dispatchEngineFixture()
	installDispatchFixture(t, engine)
	const path = "/api/v1/tasks/plain/status"
	want := dispatchExpectedStatus(engine.tasks["plain"])
	for _, row := range []struct{ name, path, query, want string }{
		{"status", path, "", want},
		{"nonempty", path, "ignored=value&partial=%", want},
	} {
		result := testing.Benchmark(func(b *testing.B) {
			b.ReportAllocs()
			for i := 0; i < b.N; i++ {
				dispatchAllocationSink = Dispatch("GET", row.path, row.query, "")
			}
		})
		if dispatchAllocationSink != row.want {
			t.Fatalf("unexpected benchmark wire: %s", dispatchAllocationSink)
		}
		fmt.Printf("C38_DISPATCH_ALLOC %s %d %d\n", row.name, result.AllocsPerOp(), result.AllocedBytesPerOp())
	}
	// Positive unchanged guard control: no query/path work when inactive.
	runtimeMu.Lock()
	activeEng = nil
	runtimeMu.Unlock()
	inactive := testing.Benchmark(func(b *testing.B) {
		b.ReportAllocs()
		for i := 0; i < b.N; i++ {
			dispatchAllocationSink = Dispatch("GET", path, "", "")
		}
	})
	if dispatchAllocationSink != marshalResult(NewErrorResult("engine is not running")) {
		t.Fatal("inactive guard response changed")
	}
	fmt.Printf("C38_DISPATCH_ALLOC inactive %d %d\n", inactive.AllocsPerOp(), inactive.AllocedBytesPerOp())
}
