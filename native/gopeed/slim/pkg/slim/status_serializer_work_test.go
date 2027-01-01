package slim

import (
	"crypto/sha256"
	"encoding"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
)

// Only the actual native fetcher.Progress boundary is simulated. None of
// these tests starts the engine, real downloads, network, or disk storage.
type statusSerializerFetcher struct {
	fetcher.Fetcher
	values fetcher.Progress
	calls atomic.Uint64
}

func (f *statusSerializerFetcher) Progress() fetcher.Progress {
	f.calls.Add(1)
	return f.values
}

// Build the real upstream resource through the same public JSON field shape
// as persisted tasks; the fixture also checks every emitted file index/size.
func statusSerializerResource(t *testing.T, raw string) *base.Resource {
	t.Helper()
	var resource base.Resource
	if err := json.Unmarshal([]byte(raw), &resource); err != nil {
		t.Fatal(err)
	}
	return &resource
}

func statusSerializerWant(status base.Status, progress *Progress, total int64, files []FileRuntimeStatus) *TaskRuntimeStatus {
	result := &TaskRuntimeStatus{Status: status, Total: total, Files: files}
	if progress != nil {
		result.Used = progress.Used
		result.Speed = progress.Speed
		result.Downloaded = progress.Downloaded
		result.UploadSpeed = progress.UploadSpeed
		result.Uploaded = progress.Uploaded
	}
	return result
}

// Independent exact original JSON envelope, not the optimized route or a
// hand-assembled JSON string. Keep nil and nonnil empty slices distinct.
func statusSerializerMarshal(t *testing.T, value any) string {
	t.Helper()
	raw, err := json.Marshal(value)
	if err != nil {
		t.Fatal(err)
	}
	return string(raw)
}

func statusSerializerCheckDTO(t *testing.T) {
	t.Helper()
	for _, v := range []any{base.Status(""), new(base.Status)} {
		if _, ok := v.(json.Marshaler); ok {
			t.Fatal("status must be a concrete string, not a custom JSON marshal callback")
		}
		if _, ok := v.(encoding.TextMarshaler); ok {
			t.Fatal("status must be a concrete string, not a custom text marshal callback")
		}
	}
}

type statusSerializerTrace struct {
	actual, want []string
	success, payload int
}

func (s *statusSerializerTrace) check(t *testing.T, method, path, query, body, want string, statusSuccess bool) {
	t.Helper()
	res := Dispatch(method, path, query, body)
	if res != want || strings.HasSuffix(res, "\n") {
		t.Fatalf("%s %s: got %q, want %q", method, path, res, want)
	}
	s.actual = append(s.actual, res)
	s.want = append(s.want, want)
	if statusSuccess {
		s.success++
		s.payload += len(want)
	}
}

func (s *statusSerializerTrace) status(t *testing.T, id string, want *TaskRuntimeStatus) {
	t.Helper()
	s.check(t, "GET", "/api/v1/tasks/" + id + "/status", "", "",
		statusSerializerMarshal(t, NewOkResult(want)), true)
}

func (s *statusSerializerTrace) finish(t *testing.T) (count, success, payload int, digest string) {
	t.Helper()
	// Keep all earlier returned strings live throughout later status and
	// generic requests, including mutations and larger encoded responses.
	hash := sha256.New()
	for i, res := range s.actual {
		if res != s.want[i] {
			t.Fatalf("retained response %d mutated: got %q, want %q", i, res, s.want[i])
		}
		_, _ = fmt.Fprintln(hash, res)
	}
	return len(s.actual), s.success, s.payload, fmt.Sprintf("%x", hash.Sum(nil))
}

func statusSerializerNormalTasks(t *testing.T) (*Task, *Task, *statusSerializerFetcher) {
	t.Helper()
	empty := &Task{
		ID: "empty", Protocol: "http", Status: base.DownloadStatusRunning,
		Progress: &Progress{Used: 98000, Speed: 32123, Downloaded: 456789},
	}
	f := &statusSerializerFetcher{values: fetcher.Progress{456789}}
	one := &Task{
		ID: "one", Protocol: "http", Status: base.DownloadStatusRunning,
		Progress: &Progress{Used: 98000, Speed: 32123, Downloaded: 456789},
		Meta: &fetcher.FetcherMeta{Res: statusSerializerResource(t,
			`{"size":1048576,"files":[{"name":"episode.mp4","size":1048576}]}`)},
		fetcher: f,
	}
	return empty, one, f
}

func statusSerializerWireFixture(t *testing.T) (count, success, payload int, digest string) {
	t.Helper()
	statusSerializerCheckDTO(t)
	empty, one, f := statusSerializerNormalTasks(t)
	engine := &Engine{tasks: map[string]*Task{empty.ID: empty, one.ID: one}}
	installDispatchFixture(t, engine)
	var trace statusSerializerTrace
	for i := int64(0); i < 4096; i++ {
		// Aggregate and file values change every sample. Hash every real
		// dispatcher response while retaining earlier immutable strings.
		p := &Progress{
			Used: 123456789 + 350000000*i, Speed: 8192 + 13*i,
			Downloaded: 4096 + 128*i, Uploaded: 9*i, UploadSpeed: i,
		}
		if i%2 == 0 {
			empty.Progress = p
			trace.status(t, empty.ID, statusSerializerWant(empty.Status, p, 0, []FileRuntimeStatus{}))
		} else {
			one.Progress = p
			f.values = fetcher.Progress{p.Downloaded}
			trace.status(t, one.ID, statusSerializerWant(one.Status, p, 1048576,
				[]FileRuntimeStatus{{Index: 0, Size: 1048576, Downloaded: p.Downloaded}}))
		}
	}
	if got := f.calls.Load(); got != 2048 {
		t.Fatalf("actual fetcher.Progress reads changed: got %d, want 2048", got)
	}
	return trace.finish(t)
}

func TestStatusSerializerWireWork(t *testing.T) {
	count, success, payload, digest := statusSerializerWireFixture(t)
	fmt.Printf("C72_STATUS_WIRE %d %d %d %s\n", count, success, payload, digest)
}

func statusSerializerControlFixture(t *testing.T) (count, success, payload int, digest string) {
	t.Helper()
	statusSerializerCheckDTO(t)
	var trace statusSerializerTrace
	fail := func(msg string, code ...RespCode) string {
		return statusSerializerMarshal(t, NewErrorResult(msg, code...))
	}
	// Inactive and malformed/error routes stay on the existing serializer.
	trace.check(t, "GET", "/api/v1/tasks/%GG/status", "", "", fail("engine is not running"), false)
	engine := &Engine{tasks: map[string]*Task{}, config: &base.DownloaderStoreConfig{}}
	installDispatchFixture(t, engine)
	add := func(id string, status base.Status, progress *Progress, meta *fetcher.FetcherMeta,
		protocol string, f *statusSerializerFetcher, expectedTotal int64, expectedFiles []FileRuntimeStatus) {
		t.Helper()
		task := &Task{ID: id, Status: status, Protocol: protocol, Progress: progress, Meta: meta}
		if f != nil {
			task.fetcher = f
		}
		engine.tasks[id] = task
		trace.status(t, id, statusSerializerWant(status, progress, expectedTotal, expectedFiles))
		if f != nil && f.calls.Load() != 1 {
			t.Fatal("status must read the admitted real fetcher exactly once")
		}
	}
	res := func(raw string) *fetcher.FetcherMeta {
		return &fetcher.FetcherMeta{Res: statusSerializerResource(t, raw)}
	}
	empty := []FileRuntimeStatus{}
	p := &Progress{Used: 9223372036854775807, Speed: -9223372036854775807 - 1,
		Downloaded: 43, Uploaded: -3, UploadSpeed: 0}
	add("nil-meta", base.DownloadStatusPause, nil, nil, "http", nil, 0, empty)
	add("opts-http", base.DownloadStatusReady, p, &fetcher.FetcherMeta{Opts: &base.Options{Size: 1234}},
		"http", nil, 1234, empty)
	add("opts-other", base.DownloadStatusWait, p, &fetcher.FetcherMeta{Opts: &base.Options{Size: 1234}},
		"hls", nil, 0, empty)

	add("nil-files", base.DownloadStatusRunning, p, res(`{"size":50,"files":null}`),
		"http", &statusSerializerFetcher{values: fetcher.Progress{13}}, 50, empty)
	add("empty-files", base.DownloadStatusRunning, p, res(`{"size":50,"files":[]}`),
		"http", &statusSerializerFetcher{values: fetcher.Progress{13}}, 50, empty)
	add("no-fetcher", base.DownloadStatusDone, p, res(`{"size":55,"files":[{"size":55}]}`),
		"http", nil, 55, empty)
	add("multi", base.DownloadStatusRunning, p,
		res(`{"size":30000,"files":[{"size":10000},null,{"size":16000},{"size":4000}]}`),
		"http", &statusSerializerFetcher{values: fetcher.Progress{1024,999,4096,2048,123}},
		30000, []FileRuntimeStatus{
			{Index: 0, Size: 10000, Downloaded: 1024},
			{Index: 2, Size: 16000, Downloaded: 4096},
			{Index: 3, Size: 4000, Downloaded: 2048},
		})
	add("short-progress", base.DownloadStatusRunning, p,
		res(`{"size":15,"files":[{"size":5},{"size":10}]}`),
		"http", &statusSerializerFetcher{values: fetcher.Progress{3}},
		15, []FileRuntimeStatus{{Index:0,Size:5,Downloaded:3}})
	add("nil-progress", base.DownloadStatusRunning, p,
		res(`{"size":55,"files":[{"size":55}]}`),
		"http", &statusSerializerFetcher{}, 55, empty)
	add("empty-progress", base.DownloadStatusRunning, p,
		res(`{"size":55,"files":[{"size":55}]}`),
		"http", &statusSerializerFetcher{values: fetcher.Progress{}}, 55, empty)

	const special = "雪<&>\x00\xff\xfe\t\r\n\u2028\u2029\"\\"
	add("special", base.Status(special), p, nil, "http", nil, 0, empty)
	add("empty-status", base.Status(""), nil, nil, "", nil, 0, empty)

	// Actual status field escaping/retention at payload size class edges.
	// RuntimeStatus never returns a nil result or a nil Files slice on
	// success; the generic serializer's unreachable shapes stay untouched.
	baseWire := statusSerializerMarshal(t, NewOkResult(statusSerializerWant(base.Status(""), nil, 0, empty)))
	long := &Task{ID:"long"}
	engine.tasks[long.ID] = long
	limits := []int{
		255,256,257,287,288,289,319,320,321,383,384,385,511,512,513,
		767,768,769,1023,1024,1025,1535,1536,1537,2047,2048,2049,4095,4096,4097,
	}
	for _, limit := range limits {
		if limit < len(baseWire) {
			t.Fatalf("status payload boundary %d below base %d", limit, len(baseWire))
		}
		long.Status = base.Status(strings.Repeat("x",limit-len(baseWire)))
		want := statusSerializerMarshal(t, NewOkResult(statusSerializerWant(long.Status,nil,0,empty)))
		if len(want) != limit {
			t.Fatalf("want exact payload boundary %d, got %d", limit,len(want))
		}
		trace.check(t,"GET","/api/v1/tasks/long/status","ignored=%","ignored",want,true)
	}
	for _, n := range []int{1,7,63,127} {
		long.Status = base.Status(strings.Repeat(special,n))
		trace.status(t,long.ID,statusSerializerWant(long.Status,nil,0,empty))
	}
	if got := marshalResult(NewOkResult((*TaskRuntimeStatus)(nil))); got != `{"code":0,"msg":"","data":null}` {
		t.Fatalf("generic nullable DTO unchanged: %s",got)
	}
	nilFiles := statusSerializerWant(base.DownloadStatusReady,nil,0,nil)
	emptyFiles := statusSerializerWant(base.DownloadStatusReady,nil,0,empty)
	if a,b := marshalResult(NewOkResult(nilFiles)),marshalResult(NewOkResult(emptyFiles));
		!strings.HasSuffix(a,`"files":null}}`) || !strings.HasSuffix(b,`"files":[]}}`) {
		t.Fatalf("generic nullable vs empty slice changed: %s %s",a,b)
	}

	deleted := &Task{ID:"deleted",Status:base.DownloadStatusRunning}
	deleted.deleted.Store(true)
	engine.tasks[deleted.ID] = deleted
	for _, id := range []string{"deleted","missing","%00"} {
		trace.check(t,"GET","/api/v1/tasks/"+id+"/status","","",fail("task not found",CodeTaskNotFound),false)
	}
	trace.check(t,"GET","/api/v1/tasks/%GG/status","","",fail("param invalid: id",CodeInvalidParam),false)
	trace.check(t,"POST","/api/v1/tasks/long/status","","{}",
		fail("route not found: POST /api/v1/tasks/long/status",CodeInvalidParam),false)
	trace.check(t,"GET","/api/v1/tasks/long/status/extra","","",
		fail("route not found: GET /api/v1/tasks/long/status/extra",CodeInvalidParam),false)
	trace.check(t,"GET","/api/v1/config","","",statusSerializerMarshal(t,NewOkResult(engine.GetConfig())),false)

	if trace.success != 46 || len(trace.actual) != 54 {
		t.Fatalf("control fixture success/total got %d/%d, want 46/54",trace.success,len(trace.actual))
	}
	return trace.finish(t)
}

func TestStatusSerializerControlsWork(t *testing.T) {
	count,success,payload,digest := statusSerializerControlFixture(t)
	fmt.Printf("C72_STATUS_CONTROL_WIRE %d %d %d %s\n",count,success,payload,digest)
}

func TestStatusSerializerConcurrentStatus(t *testing.T) {
	// Real aggregate status lock, immutable one-file fetcher data and
	// simultaneous status readers; no fake synchronization in Dispatch.
	_, one, f := statusSerializerNormalTasks(t)
	one.Progress = &Progress{}
	f.values = fetcher.Progress{123}
	engine := &Engine{tasks:map[string]*Task{one.ID:one}}
	installDispatchFixture(t,engine)
	const count = 1024
	start := make(chan struct{})
	var wg sync.WaitGroup
	wg.Add(1)
	go func(){
		defer wg.Done(); <-start
		for i:=int64(1);i<=count;i++ {
			one.statusMu.Lock()
			one.Progress.Downloaded=i
			one.Progress.Speed=2*i
			one.Progress.Used=3*i
			one.statusMu.Unlock()
		}
	}()
	for worker:=0;worker<4;worker++ {
		wg.Add(1)
		go func(){
			defer wg.Done(); <-start
			var previous int64
			for i:=0;i<count/4;i++ {
				wire:=Dispatch("GET","/api/v1/tasks/one/status","","")
				var result Result[*TaskRuntimeStatus]
				if err:=json.Unmarshal([]byte(wire),&result);err!=nil || result.Code!=CodeOk || result.Data==nil || strings.HasSuffix(wire,"\n") {
					t.Errorf("invalid concurrent status: %q, err=%v",wire,err)
					continue
				}
				p:=result.Data
				if p.Downloaded<previous || p.Downloaded>count || p.Speed!=2*p.Downloaded || p.Used!=3*p.Downloaded ||
					len(p.Files)!=1 || p.Files[0]!=(FileRuntimeStatus{Index:0,Size:1048576,Downloaded:123}) ||
					p.Total!=1048576 || p.Status!=base.DownloadStatusRunning {
					t.Errorf("incoherent concurrent one-file status %+v",p)
				}
				previous=p.Downloaded
			}
		}()
	}
	close(start)
	wg.Wait()
	if f.calls.Load()!=count || one.Progress.Downloaded!=count {
		t.Fatal("lost concurrent native status read or update")
	}
	fmt.Printf("C72_STATUS_CONCURRENT %d %d\n",count,f.calls.Load())
}

var statusSerializerAllocSink string

func TestStatusSerializerAllocationWork(t *testing.T) {
	empty,one,_:=statusSerializerNormalTasks(t)
	multi:=&Task{ID:"multi",Status:base.DownloadStatusRunning,Progress:&Progress{Downloaded:5120},
		Meta:&fetcher.FetcherMeta{Res:statusSerializerResource(t,
			`{"size":24000,"files":[{"size":10000},{"size":10000},{"size":4000}]}`)},
		fetcher:&statusSerializerFetcher{values:fetcher.Progress{1024,2048,2048}}}
	long:=&Task{ID:"long",Status:base.Status(strings.Repeat("x",4096))}
	engine:=&Engine{tasks:map[string]*Task{empty.ID:empty,one.ID:one,multi.ID:multi,long.ID:long}}
	installDispatchFixture(t,engine)
	type row struct {name,id,want string}
	want:=func(status *TaskRuntimeStatus)string{return statusSerializerMarshal(t,NewOkResult(status))}
	rows:=[]row{
		{"empty","empty",want(statusSerializerWant(empty.Status,empty.Progress,0,[]FileRuntimeStatus{}))},
		{"one","one",want(statusSerializerWant(one.Status,one.Progress,1048576,[]FileRuntimeStatus{{Index:0,Size:1048576,Downloaded:456789}}))},
		{"multi","multi",want(statusSerializerWant(multi.Status,multi.Progress,24000,[]FileRuntimeStatus{
			{Index:0,Size:10000,Downloaded:1024},{Index:1,Size:10000,Downloaded:2048},{Index:2,Size:4000,Downloaded:2048},
		}))},
		{"long","long",want(statusSerializerWant(long.Status,nil,0,[]FileRuntimeStatus{}))},
		{"missing","missing",statusSerializerMarshal(t,NewErrorResult("task not found",CodeTaskNotFound))},
	}
	report:=func(r row){
		path:="/api/v1/tasks/"+r.id+"/status"
		// Ordinary optimized Go allocator, real route, no instrumentation.
		result:=testing.Benchmark(func(b *testing.B){
			b.ReportAllocs()
			for i:=0;i<b.N;i++ {
				statusSerializerAllocSink=Dispatch("GET",path,"","")
			}
		})
		if statusSerializerAllocSink!=r.want {
			t.Fatalf("%s allocation benchmark wire changed: %q",r.name,statusSerializerAllocSink)
		}
		fmt.Printf("C72_STATUS_ALLOC %s %d %d %d\n",r.name,result.AllocsPerOp(),result.AllocedBytesPerOp(),len(r.want))
	}
	for _,r:=range rows{report(r)}
	runtimeMu.Lock()
	activeEng=nil
	runtimeMu.Unlock()
	report(row{"inactive","empty",statusSerializerMarshal(t,NewErrorResult("engine is not running"))})
}
