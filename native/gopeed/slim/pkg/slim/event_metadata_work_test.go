package slim

import (
	"crypto/sha256"
	"errors"
	"fmt"
	"runtime"
	"strings"
	"testing"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
)

// Use the real Engine.emitEvent and Task/FetcherMeta/Request. A zero Engine
// plus a synchronous listener needs neither a started engine nor storage,
// fetchers, network, filesystem paths, or real download tasks.
func eventMetadataTask(id, name string, labels map[string]string) *Task {
	return &Task{
		ID: id,
		Meta: &fetcher.FetcherMeta{
			Req:  &base.Request{Labels: labels},
			Opts: &base.Options{Name: name},
		},
	}
}

const (
	eventMetadataVideoWire = `{"type":"task.progress","taskId":"gp_video","name":"Episode-012345abcdef.mp4","displayName":"Episode.mp4"}`
	eventMetadataMangaWire = `{"type":"task.progress","taskId":"gp_manga","name":"0004.jpg","displayName":"0004.jpg","groupId":"explicit-group","groupName":"Chapter 7","groupTotal":12}`
)

func eventMetadataNormalTasks() (*Task, *Task) {
	video := eventMetadataTask("gp_video", "Episode-012345abcdef.mp4", map[string]string{
		"aw_task_id":       "aw_v2_dl_012345abcdef00000000000000000001_g1",
		"aw_display_name":  " Episode.mp4 ",
	})
	manga := eventMetadataTask("gp_manga", "0004.jpg", map[string]string{
		"aw_task_id":       "aw_v2_manga_legacy_g1_p0004",
		"aw_display_name":  "0004.jpg",
		"aw_group_id":      " explicit-group ",
		"aw_group_name":    " Chapter 7 ",
		"aw_group_total":   " 12 ",
	})
	return video, manga
}

// Same actual, ordinary 2- and 5-label events in both the uninstrumented
// native test and the temporary CI operation-counter test.
func eventMetadataProgressFixture(t *testing.T) []string {
	t.Helper()
	video, manga := eventMetadataNormalTasks()
	engine := &Engine{}
	wire := make([]string, 0, 512)
	engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		wire = append(wire, payload)
	})
	for i := 0; i < 256; i++ {
		engine.emitEvent(TaskEventProgress, video, nil)
		engine.emitEvent(TaskEventProgress, manga, nil)
	}
	if len(wire) != 512 {
		t.Fatalf("got %d events, want 512", len(wire))
	}
	for i, got := range wire {
		want := eventMetadataVideoWire
		if i%2 == 1 {
			want = eventMetadataMangaWire
		}
		if got != want {
			t.Fatalf("event %d: got %s, want %s", i, got, want)
		}
	}
	return wire
}

func TestEventMetadataWireWork(t *testing.T) {
	wire := eventMetadataProgressFixture(t)
	fmt.Printf("C34_EVENT_WIRE %d %x\n", len(wire), sha256.Sum256([]byte(strings.Join(wire, "\n"))))
}

func TestEventMetadataFallbacks(t *testing.T) {
	engine := &Engine{}
	var wire []string
	engine.SubscribeTaskEvents(AllTaskEventMask, func(payload string) {
		wire = append(wire, payload)
	})
	legacy := eventMetadataTask("legacy", "  Show-012345abcdef.mp4  ", map[string]string{
		"aw_task_id":       "\taw_v2_manga_legacy_g1_p0004\n",
		"aw_group_id":      " ",
		"aw_group_name":    "\u2003Chapter 3\t",
		"aw_group_total":   " -2 ",
		"aw_display_name":  "\t",
		"unrelated":      "not event metadata",
	})
	engine.emitEvent(TaskEventStart, legacy, nil)

	// Mutate the real name and existing map under the same lock. The next
	// event must not reuse a previous snapshot or derived group.
	legacy.statusMu.Lock()
	legacy.Meta.Opts.Name = "changed.mp4"
	legacy.Meta.Req.Labels["aw_group_id"] = " explicit "
	legacy.Meta.Req.Labels["aw_group_name"] = "  New chapter "
	legacy.Meta.Req.Labels["aw_group_total"] = " 42 "
	legacy.Meta.Req.Labels["aw_display_name"] = "\u2003Changed title\n"
	legacy.statusMu.Unlock()
	engine.emitEvent(TaskEventProgress, legacy, nil)

	legacy.statusMu.Lock()
	for key := range legacy.Meta.Req.Labels {
		delete(legacy.Meta.Req.Labels, key)
	}
	legacy.Meta.Req.Labels["aw_group_total"] = "99999999999999999999999999999999999999"
	legacy.statusMu.Unlock()
	engine.emitEvent(TaskEventPause, legacy, nil)

	legacy.statusMu.Lock()
	legacy.Meta.Req = nil
	legacy.Meta.Opts = nil
	legacy.Meta.Res = &base.Resource{}
	legacy.Meta.Res.Name = "resource-name.mp4"
	legacy.statusMu.Unlock()
	engine.emitEvent(TaskEventDone, legacy, nil)

	legacy.statusMu.Lock()
	legacy.Meta = nil
	legacy.statusMu.Unlock()
	engine.emitEvent(TaskEventError, legacy, errors.New("fixture error"))
	engine.emitEvent(TaskEventDelete, legacy, nil)

	want := []string{
		`{"type":"task.start","taskId":"legacy","name":"  Show-012345abcdef.mp4  ","displayName":"Show.mp4","groupId":"aw_v2_manga_legacy_g1","groupName":"Chapter 3"}`,
		`{"type":"task.progress","taskId":"legacy","name":"changed.mp4","displayName":"Changed title","groupId":"explicit","groupName":"New chapter","groupTotal":42}`,
		`{"type":"task.pause","taskId":"legacy","name":"changed.mp4","displayName":"changed.mp4"}`,
		`{"type":"task.done","taskId":"legacy","name":"resource-name.mp4","displayName":"resource-name.mp4"}`,
		`{"type":"task.error","taskId":"legacy","error":"fixture error"}`,
		`{"type":"task.delete","taskId":"legacy"}`,
	}

	// Empty/nil labels, malformed/zero totals, and unrelated keys never
	// produce group fields; the receiver still gets the original raw name.
	for _, labels := range []map[string]string{
		nil,
		{},
		{"aw_group_total": "zero"},
		{"aw_group_total": "0", "aw_task_id": "not-a-manga-page"},
		{"aw_display_name": " ", "aw_group_id": "\u2003", "aw_group_name": " "},
	} {
		engine.emitEvent(TaskEventProgress, eventMetadataTask("empty", "Normal 2026-1080.mp4", labels), nil)
		want = append(want, `{"type":"task.progress","taskId":"empty","name":"Normal 2026-1080.mp4","displayName":"Normal 2026-1080.mp4"}`)
	}

	// Mask, invalid combined mask, nil task, subscriber replacement and
	// disabled listener behavior remain at exactly the same admission boundary.
	engine.emitEvent(TaskEventProgress, nil, nil)
	engine.emitEvent(TaskEventStart|TaskEventProgress, legacy, nil)
	engine.SubscribeTaskEvents(TaskEventDone, func(payload string) {
		wire = append(wire, payload)
	})
	engine.emitEvent(TaskEventProgress, legacy, nil)
	engine.emitEvent(TaskEventDone, legacy, nil)
	want = append(want, `{"type":"task.done","taskId":"legacy"}`)
	engine.SubscribeTaskEvents(0, nil)
	engine.emitEvent(TaskEventDone, legacy, nil)
	engine.SubscribeTaskEvents(AllTaskEventMask, nil)
	engine.emitEvent(TaskEventStart, legacy, nil)
	if len(wire) != len(want) {
		t.Fatalf("got %d events, want %d", len(wire), len(want))
	}
	for i, got := range wire {
		if got != want[i] {
			t.Fatalf("event %d: got %s, want %s", i, got, want[i])
		}
	}

	// Unlike a fresh emitted event, an existing event may already hold other
	// values. The original metadata helper only overwrites present fields.
	existing := TaskEvent{
		Type: "task.progress", TaskID: "preexisting", Name: "old",
		DisplayName: "keep-title", GroupID: "keep-id", GroupName: "keep-group", GroupTotal: 9,
	}
	populateEventMetadata(&existing, &Task{})
	if existing.Name != "" || existing.Type != "task.progress" || existing.TaskID != "preexisting" ||
		existing.DisplayName != "keep-title" || existing.GroupID != "keep-id" ||
		existing.GroupName != "keep-group" || existing.GroupTotal != 9 {
		t.Fatalf("changed absent-field semantics: %+v", existing)
	}
	fmt.Printf("C34_EVENT_FALLBACK_WIRE %d %x\n", len(wire), sha256.Sum256([]byte(strings.Join(wire, "\n"))))
}

func TestEventMetadataConcurrentSnapshot(t *testing.T) {
	task := eventMetadataTask("coherent", "a.mp4", map[string]string{
		"aw_task_id":       "aw_v2_manga_a_g1_p0001",
		"aw_display_name":  "A",
		"aw_group_id":      " ",
		"aw_group_name":    "Group A",
		"aw_group_total":   "7",
	})
	const a = `{"type":"task.progress","taskId":"coherent","name":"a.mp4","displayName":"A","groupId":"aw_v2_manga_a_g1","groupName":"Group A","groupTotal":7}`
	const b = `{"type":"task.progress","taskId":"coherent","name":"b.mp4","displayName":"B","groupId":"explicit-b","groupName":"Group B","groupTotal":8}`
	const count = 1024
	var received, invalidCount int
	var invalid string
	engine := &Engine{}
	engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		received++
		if payload != a && payload != b {
			invalidCount++
			invalid = payload
		}
	})

	// Deliberately change every consumed input, including the in-place shared
	// label map, while another goroutine emits. The race-detector run verifies
	// neither path reads the mutable map after dropping task.statusMu.
	start, done := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(done)
		<-start
		for i := 0; i < count; i++ {
			task.statusMu.Lock()
			labels := task.Meta.Req.Labels
			if i%2 == 0 {
				task.Meta.Opts.Name = "b.mp4"
				labels["aw_task_id"] = "aw_v2_manga_ignored_g1_p0002"
				labels["aw_display_name"] = "B"
				labels["aw_group_id"] = "explicit-b"
				labels["aw_group_name"] = "Group B"
				labels["aw_group_total"] = "8"
			} else {
				task.Meta.Opts.Name = "a.mp4"
				labels["aw_task_id"] = "aw_v2_manga_a_g1_p0001"
				labels["aw_display_name"] = "A"
				delete(labels, "aw_group_id")
				labels["aw_group_name"] = "Group A"
				labels["aw_group_total"] = "7"
			}
			task.statusMu.Unlock()
			runtime.Gosched()
		}
	}()
	close(start)
	for i := 0; i < count; i++ {
		engine.emitEvent(TaskEventProgress, task, nil)
		runtime.Gosched()
	}
	<-done
	if received != count || invalidCount != 0 {
		t.Fatalf("incoherent event: received=%d, invalid=%d, last invalid=%q", received, invalidCount, invalid)
	}
}

var eventMetadataAllocationSink TaskEvent

func TestEventMetadataAllocationWork(t *testing.T) {
	video, manga := eventMetadataNormalTasks()
	for _, row := range []struct {
		name string
		task *Task
	}{
		{"video", video},
		{"manga", manga},
	} {
		// Actual Go allocator measurements in a separate uninstrumented test.
		// Keeping the value in a sink prevents unused-result elimination. Do
		// not assume map clones escape to the heap for these small label sets.
		allocs := testing.AllocsPerRun(1000, func() {
			eventMetadataAllocationSink = TaskEvent{}
			populateEventMetadata(&eventMetadataAllocationSink, row.task)
		})
		if eventMetadataAllocationSink.DisplayName == "" {
			t.Fatalf("lost metadata for %s", row.name)
		}
		fmt.Printf("C34_EVENT_ALLOCS %s %.0f\n", row.name, allocs)
	}
}
