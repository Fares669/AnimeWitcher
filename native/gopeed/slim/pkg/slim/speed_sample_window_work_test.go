package slim

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"hash"
	"runtime"
	"sync"
	"testing"
	"time"
	"unsafe"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
)

// Only the real fetcher.Progress boundary is simulated. The production
// sampleProgress, RuntimeStatus and progress wire serializer are exercised
// unchanged. No HTTP fetcher, engine startup, real transfers, or disk access.
type speedWindowProbeFetcher struct {
	fetcher.Fetcher
	values  fetcher.Progress
	calls   int
	startFn func() error
	waitFn  func() error
}

func (f *speedWindowProbeFetcher) Progress() fetcher.Progress {
	f.calls++
	return f.values
}
func (f *speedWindowProbeFetcher) Start() error { return f.startFn() }
func (f *speedWindowProbeFetcher) Wait() error  { return f.waitFn() }

// Independent linear reference for the original ordered-prefix semantics.
// In particular, out-of-order samples do not allow skipping a retained head,
// the cutoff is strict, and two samples remain even across a long gap.
type speedWindowReference struct {
	samples   []speedSample
	progress  Progress
	lastTime  time.Time
	lastBytes int64
}

func (r *speedWindowReference) accept(now time.Time, total int64) {
	elapsed := now.Sub(r.lastTime)
	if elapsed > 0 && total >= r.lastBytes {
		r.progress.Used += elapsed.Nanoseconds()
	}
	r.progress.Downloaded = total
	r.samples = append(r.samples, speedSample{at: now, bytes: total})
	cutoff := now.Add(-3 * time.Second)
	for len(r.samples) > 2 && r.samples[0].at.Before(cutoff) {
		r.samples = r.samples[1:]
	}
	if len(r.samples) >= 2 {
		first := r.samples[0]
		dt := now.Sub(first.at).Seconds()
		if dt > 0 && total >= first.bytes {
			r.progress.Speed = int64(float64(total-first.bytes) / dt)
		}
	}
	r.lastTime, r.lastBytes = now, total
}

type speedWindowFixture struct {
	engine *Engine
	task   *Task
	fetch  *speedWindowProbeFetcher
	ref    speedWindowReference
}

func newSpeedWindowFixture(origin time.Time) *speedWindowFixture {
	f := &speedWindowProbeFetcher{}
	task := &Task{
		ID: "fixture", Status: base.DownloadStatusRunning,
		fetcher: f, lastSampleTime: origin,
	}
	return &speedWindowFixture{
		engine: &Engine{tasks: map[string]*Task{task.ID: task}},
		task: task, fetch: f, ref: speedWindowReference{lastTime: origin},
	}
}

func (s *speedWindowFixture) check(t *testing.T, now time.Time, values fetcher.Progress, digest hash.Hash) {
	t.Helper()
	s.fetch.values = values
	calls := s.fetch.calls
	s.engine.sampleProgress(s.task, s.fetch, now)
	s.ref.accept(now, values.TotalDownloaded())
	if s.fetch.calls != calls+1 || s.task.Progress == nil || *s.task.Progress != s.ref.progress ||
		s.task.lastSampleTime != s.ref.lastTime || s.task.lastSampleBytes != s.ref.lastBytes ||
		s.task.UpdatedAt != now {
		t.Fatalf("sample differs at %v: got %+v, want %+v", now, s.task.Progress, s.ref.progress)
	}
	if digest != nil {
		status, err := s.engine.RuntimeStatus(s.task.ID)
		if err != nil {
			t.Fatal(err)
		}
		want := &TaskRuntimeStatus{
			Status: s.task.Status, Used: s.ref.progress.Used,
			Speed: s.ref.progress.Speed, Downloaded: s.ref.progress.Downloaded,
			UploadSpeed: s.ref.progress.UploadSpeed, Uploaded: s.ref.progress.Uploaded,
			Files: []FileRuntimeStatus{},
		}
		wire := marshalResult(NewOkResult(status))
		wantWire := marshalResult(NewOkResult(want))
		if wire != wantWire || s.fetch.calls != calls+1 {
			t.Fatalf("native runtime status changed: %s, want %s", wire, wantWire)
		}
		_, _ = fmt.Fprintln(digest, wire)
	}
}

const (
	speedWindowFixtureTasks   = 32
	speedWindowFixtureSamples = 857 // five minutes at the production 350ms cadence
)

func speedWindowSteadyFixture(t *testing.T) (int, string) {
	t.Helper()
	origin := time.Unix(100, 0).UTC()
	digest := sha256.New()
	for taskIndex := 0; taskIndex < speedWindowFixtureTasks; taskIndex++ {
		fixture := newSpeedWindowFixture(origin)
		values := fetcher.Progress{0, 0}
		var total int64
		for i := 1; i <= speedWindowFixtureSamples; i++ {
			total += int64(1+(i+taskIndex)%19) * 1024
			values[0], values[1] = total/3, total-total/3
			fixture.check(t, origin.Add(time.Duration(i)*350*time.Millisecond), values, digest)
		}
	}
	return speedWindowFixtureTasks * speedWindowFixtureSamples, fmt.Sprintf("%x", digest.Sum(nil))
}

func TestSpeedWindowSteadyWire(t *testing.T) {
	count, digest := speedWindowSteadyFixture(t)
	fmt.Printf("C36_SPEED_STEADY_WIRE %d %s\n", count, digest)
}

func TestSpeedWindowEdgeWire(t *testing.T) {
	// Add to an actual monotonic time.Time; only relative durations appear
	// in wire status. Includes strict cutoff at 3s, one-ns movement, equal
	// timestamps, backward order, nil progress, negative and smaller totals.
	origin := time.Now()
	fixture := newSpeedWindowFixture(origin)
	fixture.task.Progress = &Progress{Used: 17, Speed: 23, Downloaded: 31, Uploaded: 3, UploadSpeed: 2}
	fixture.task.lastSampleBytes = 31
	fixture.ref.progress = *fixture.task.Progress
	fixture.ref.lastBytes = 31
	digest := sha256.New()
	rows := []struct {
		offset time.Duration
		values fetcher.Progress
	}{
		{0, fetcher.Progress{10, 20}},
		{0, fetcher.Progress{31}},
		{time.Second, fetcher.Progress{40, 50}},
		{3 * time.Second, fetcher.Progress{110}},
		{3*time.Second + time.Nanosecond, fetcher.Progress{120}},
		{2 * time.Second, fetcher.Progress{140}},
		{2*time.Second + time.Nanosecond, nil},
		{2*time.Second + time.Nanosecond, fetcher.Progress{-7}},
		{4 * time.Second, fetcher.Progress{80}},
		{10 * time.Second, fetcher.Progress{1024}},
		{10 * time.Second, fetcher.Progress{2048}},
		{10*time.Second + time.Nanosecond, fetcher.Progress{2048, 7}},
		{5 * time.Second, fetcher.Progress{7}},
		{11 * time.Second, fetcher.Progress{3}},
		{30 * time.Second, fetcher.Progress{4096}},
	}
	for _, row := range rows {
		fixture.check(t, origin.Add(row.offset), row.values, digest)
	}
	fmt.Printf("C36_SPEED_EDGE_WIRE %d %x\n", len(rows), digest.Sum(nil))
}

// A large dense history, a backward sample and a gap retaining just the last
// two samples, then normal cadence again. The optional callback observes
// actual native backing capacity in the temporary paired work witness.
func speedWindowBurstFixture(t *testing.T, phase func(string)) (int, string) {
	t.Helper()
	origin := time.Unix(300, 0).UTC()
	fixture := newSpeedWindowFixture(origin)
	digest := sha256.New()
	values := fetcher.Progress{0}
	for i := 1; i <= 1024; i++ {
		values[0] = int64(i) * 31
		fixture.check(t, origin.Add(time.Duration(i)*time.Millisecond), values, digest)
	}
	if phase != nil {
		phase("burst")
	}
	// Force a wrapped growth: drop a prefix but keep the live suffix, add
	// a second dense burst, then move backwards and expire the whole prefix.
	for i := 0; i < 2048; i++ {
		values[0] += int64(i + 1)
		fixture.check(t, origin.Add(3500*time.Millisecond+time.Duration(i)*time.Millisecond), values, digest)
	}
	if phase != nil {
		phase("burst-wrapped")
	}
	fixture.check(t, origin.Add(-time.Second), fetcher.Progress{11}, digest)
	fixture.check(t, origin.Add(10*time.Second), fetcher.Progress{95}, digest)
	if phase != nil {
		phase("gap")
	}
	for i := 1; i <= 64; i++ {
		values[0] = int64(95 + i*500)
		fixture.check(t, origin.Add(10*time.Second+time.Duration(i)*350*time.Millisecond), values, digest)
	}
	if phase != nil {
		phase("recovered")
	}
	return 1024 + 2048 + 2 + 64, fmt.Sprintf("%x", digest.Sum(nil))
}

func TestSpeedWindowBurstWire(t *testing.T) {
	count, digest := speedWindowBurstFixture(t, nil)
	fmt.Printf("C36_SPEED_BURST_WIRE %d %s\n", count, digest)
}

func TestSpeedWindowReset(t *testing.T) {
	// Start the real task lifecycle with a deliberately held, non-network
	// Start() boundary. It cannot launch the ticker/watcher or any fetcher.
	origin := time.Now().Add(-time.Second)
	fixture := newSpeedWindowFixture(origin)
	fixture.check(t, origin.Add(10*time.Millisecond), fetcher.Progress{100}, nil)
	fixture.check(t, origin.Add(100*time.Millisecond), fetcher.Progress{500}, nil)
	task, engine, f := fixture.task, fixture.engine, fixture.fetch
	task.Status = base.DownloadStatusPause
	task.Meta = &fetcher.FetcherMeta{Res: &base.Resource{}}
	engine.storage = NewMemStorage()
	engine.config = &base.DownloaderStoreConfig{}
	if err := engine.storage.Setup([]string{bucketTask, bucketSave}); err != nil {
		t.Fatal(err)
	}
	started, release := make(chan struct{}), make(chan struct{})
	f.startFn = func() error {
		close(started)
		<-release
		return errors.New("intentional in-memory start failure")
	}
	prior := *task.Progress
	engine.startTask(task)
	defer func() {
		close(release)
		engine.wg.Wait()
	}()
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("in-memory start did not reach its held boundary")
	}

	task.statusMu.Lock()
	resetTime, resetBytes := task.lastSampleTime, task.lastSampleBytes
	gotStatus, gotGeneration := task.Status, task.runGeneration
	gotProgress := *task.Progress
	task.statusMu.Unlock()
	if gotStatus != base.DownloadStatusRunning || gotGeneration != 1 ||
		resetBytes != prior.Downloaded || gotProgress != prior {
		t.Fatalf("wrong per-generation start reset: %+v", gotProgress)
	}

	// The old history must be gone: the first sample preserves the initial
	// speed, and the second calculates speed from only the new generation.
	fixture.ref = speedWindowReference{lastTime: resetTime, lastBytes: resetBytes, progress: prior}
	fixture.check(t, resetTime.Add(100*time.Millisecond), fetcher.Progress{2000}, nil)
	fixture.check(t, resetTime.Add(200*time.Millisecond), fetcher.Progress{3000}, nil)
}

func TestSpeedWindowFinalSample(t *testing.T) {
	// The actual Wait watcher performs the final sample before setting Done.
	// No network/ticker: a controlled Wait returns and the result lives in
	// ordinary in-memory Gopeed storage.
	origin := time.Now().Add(-time.Second)
	fixture := newSpeedWindowFixture(origin)
	fixture.check(t, origin.Add(10*time.Millisecond), fetcher.Progress{100}, nil)
	fixture.check(t, origin.Add(100*time.Millisecond), fetcher.Progress{500}, nil)
	task, engine, f := fixture.task, fixture.engine, fixture.fetch
	task.Meta = &fetcher.FetcherMeta{Res: &base.Resource{}}
	task.Meta.Res.Size = 4096
	task.runGeneration = 1
	engine.storage = NewMemStorage()
	engine.config = &base.DownloaderStoreConfig{}
	if err := engine.storage.Setup([]string{bucketTask, bucketSave}); err != nil {
		t.Fatal(err)
	}
	f.values = fetcher.Progress{900, 100}
	calls := f.calls
	f.waitFn = func() error { return nil }
	done := make(chan string, 1)
	engine.SubscribeTaskEvents(TaskEventDone, func(payload string) { done <- payload })
	engine.ensureWatcher(task, f)
	select {
	case payload := <-done:
		if payload != `{"type":"task.done","taskId":"fixture"}` {
			t.Fatalf("unexpected final callback: %s", payload)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("in-memory final watcher did not finish")
	}
	task.statusMu.Lock()
	defer task.statusMu.Unlock()
	if f.calls != calls+1 || task.Status != base.DownloadStatusDone || task.DoneAt == nil ||
		task.Progress.Speed != 0 || task.Progress.Downloaded != 4096 || task.lastSampleBytes != 1000 ||
		task.watchedFetcher != nil {
		t.Fatalf("wrong final sample/progress: %+v", task.Progress)
	}
}

func TestSpeedWindowConcurrentStatus(t *testing.T) {
	// RuntimeStatus may read the task while the actual speed sampler updates
	// it. Meta is nil so the status reader does not ask our mutable fake
	// fetcher for its separate per-file progress.
	origin := time.Unix(500, 0).UTC()
	fixture := newSpeedWindowFixture(origin)
	var wait sync.WaitGroup
	start := make(chan struct{})
	wait.Add(1)
	go func() {
		defer wait.Done()
		<-start
		for i := 1; i <= 1024; i++ {
			fixture.fetch.values = fetcher.Progress{int64(i) * 1000}
			fixture.engine.sampleProgress(fixture.task, fixture.fetch, origin.Add(time.Duration(i)*350*time.Millisecond))
			runtime.Gosched()
		}
	}()
	close(start)
	var previous int64
	for i := 0; i < 1024; i++ {
		status, err := fixture.engine.RuntimeStatus(fixture.task.ID)
		if err != nil || status.Downloaded < previous ||
			status.Downloaded < 0 || status.Downloaded > 1024*1000 {
			t.Errorf("incoherent concurrent status: %+v, err=%v", status, err)
		} else {
			previous = status.Downloaded
		}
		runtime.Gosched()
	}
	wait.Wait()
	if fixture.task.Progress.Downloaded != 1024*1000 || fixture.fetch.calls != 1024 {
		t.Fatal("lost a native sample")
	}
}

var speedWindowAllocationSink *Task

func TestSpeedWindowAllocationWork(t *testing.T) {
	fmt.Printf("C36_SPEED_TASK_SIZE %d\n", unsafe.Sizeof(Task{}))
	origin := time.Unix(100, 0).UTC()
	engine := &Engine{}
	f := &speedWindowProbeFetcher{values: fetcher.Progress{0}}

	warm := testing.Benchmark(func(b *testing.B) {
		task := &Task{lastSampleTime: origin, Progress: &Progress{}}
		for i := 1; i <= 64; i++ {
			f.values[0] = int64(i) * 31
			engine.sampleProgress(task, f, origin.Add(time.Duration(i)*350*time.Millisecond))
		}
		b.ReportAllocs()
		b.ResetTimer()
		for i := 65; i < b.N+65; i++ {
			f.values[0] = int64(i) * 31
			engine.sampleProgress(task, f, origin.Add(time.Duration(i)*350*time.Millisecond))
		}
		speedWindowAllocationSink = task
	})
	fmt.Printf("C36_SPEED_ALLOC warm %d %d %.6f\n", warm.AllocsPerOp(), warm.AllocedBytesPerOp(), float64(warm.MemAllocs)/float64(warm.N))

	for _, row := range []struct {
		name    string
		samples int
	}{
		{"cold1", 1},
		{"cold3", 3},
		{"cold9", 9},
		{"steady", speedWindowFixtureSamples},
	} {
		cold := testing.Benchmark(func(b *testing.B) {
			b.ReportAllocs()
			for i := 0; i < b.N; i++ {
				task := &Task{lastSampleTime: origin, Progress: &Progress{}}
				for j := 1; j <= row.samples; j++ {
					f.values[0] = int64(j) * 31
					engine.sampleProgress(task, f, origin.Add(time.Duration(j)*350*time.Millisecond))
				}
				speedWindowAllocationSink = task
			}
		})
		fmt.Printf("C36_SPEED_ALLOC %s %d %d %.6f\n", row.name, cold.AllocsPerOp(), cold.AllocedBytesPerOp(), float64(cold.MemAllocs)/float64(cold.N))
	}

	burst := testing.Benchmark(func(b *testing.B) {
		b.ReportAllocs()
		for i := 0; i < b.N; i++ {
			task := &Task{lastSampleTime: origin, Progress: &Progress{}}
			for j := 1; j <= 1024; j++ {
				f.values[0] = int64(j) * 31
				engine.sampleProgress(task, f, origin.Add(time.Duration(j)*time.Millisecond))
			}
			for j := 0; j < 2048; j++ {
				f.values[0] += int64(j + 1)
				engine.sampleProgress(task, f, origin.Add(3500*time.Millisecond+time.Duration(j)*time.Millisecond))
			}
			f.values[0] = 11
			engine.sampleProgress(task, f, origin.Add(-time.Second))
			f.values[0] = 95
			engine.sampleProgress(task, f, origin.Add(10*time.Second))
			for j := 1; j <= 64; j++ {
				f.values[0] = int64(95 + j*500)
				engine.sampleProgress(task, f, origin.Add(10*time.Second+time.Duration(j)*350*time.Millisecond))
			}
			speedWindowAllocationSink = task
		}
	})
	fmt.Printf("C36_SPEED_ALLOC burst %d %d %.6f\n", burst.AllocsPerOp(), burst.AllocedBytesPerOp(), float64(burst.MemAllocs)/float64(burst.N))
}
