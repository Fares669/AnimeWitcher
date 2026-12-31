package slim

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

// The normal fixtures are the same real video/manga Task/FetcherMeta/
// labels used for C34. This test retains every callback's string until
// all subsequent events have been emitted, then checks its exact wire.
func eventLiteralProgressFixture(t *testing.T) (int, string) {
	t.Helper()
	video, manga := eventMetadataNormalTasks()
	engine := &Engine{}
	wire := make([]string, 0, 4096)
	engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		wire = append(wire, payload)
	})
	for i := 0; i < 2048; i++ {
		engine.emitEvent(TaskEventProgress, video, nil)
		engine.emitEvent(TaskEventProgress, manga, nil)
	}
	if len(wire) != 4096 {
		t.Fatalf("got %d callbacks, want 4096", len(wire))
	}
	for i, got := range wire {
		want := eventMetadataVideoWire
		if i%2 == 1 {
			want = eventMetadataMangaWire
		}
		if got != want {
			t.Fatalf("retained callback %d got %q, want %q", i, got, want)
		}
	}
	return len(wire), fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(wire, "\n"))))
}

func TestEventLiteralProgressWork(t *testing.T) {
	count, wire := eventLiteralProgressFixture(t)
	fmt.Printf("C42_EVENT_WIRE %d %s\n", count, wire)
}

func eventLiteralExpected(t *testing.T, event TaskEvent) string {
	t.Helper()
	data, err := json.Marshal(event)
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

// All six accepted masks, ignored masks and nil task/listener, retained
// previous wires, error/HTML/control/Unicode/invalid UTF-8 escaping, and
// panic recovery with a new subscriber installed by the old callback.
// No engine startup, storage, fetchers, real downloads or network.
func eventLiteralControlFixture(t *testing.T) (int, string) {
	t.Helper()
	const name = "雪 <&> \"quote\" \\\r\n\t\x00-012345abcdef.mp4"
	const title = "عنوان\u2028\u2029\xff\xfe\x00<&>"
	const id = "gp_雪\xff\x00"
	const group = "chapter\x00<&>\xff"
	const groupName = "章\t\u2029\\"
	const failure = "fixture error\r\n\t\x00<&>\xff\u2028"

	task := eventMetadataTask(id, name, map[string]string{
		"aw_display_name": " " + title + " ",
		"aw_group_id":     " " + group + " ",
		"aw_group_name":   " " + groupName + " ",
		"aw_group_total":  " 42 ",
		"aw_task_id":      "ignored-fallback",
	})
	expected := TaskEvent{
		TaskID: id, Name: name, DisplayName: title,
		GroupID: group, GroupName: groupName, GroupTotal: 42,
	}
	engine := &Engine{}
	var wire, want []string
	record := func(payload string) { wire = append(wire, payload) }
	engine.SubscribeTaskEvents(AllTaskEventMask, record)

	cases := []struct {
		mask TaskEventMask
		name string
	}{
		{TaskEventDone, "task.done"},
		{TaskEventError, "task.error"},
		{TaskEventStart, "task.start"},
		{TaskEventProgress, "task.progress"},
		{TaskEventPause, "task.pause"},
		{TaskEventDelete, "task.delete"},
	}
	for i, row := range cases {
		event := expected
		event.Type = row.name
		var err error
		if i%2 == 1 {
			err = errors.New(failure)
			event.Error = failure
		}
		engine.emitEvent(row.mask, task, err)
		want = append(want, eventLiteralExpected(t, event))
	}

	// Every ignored branch must avoid constructing or delivering a wire.
	engine.emitEvent(TaskEventProgress, nil, nil)
	engine.emitEvent(0, task, nil)
	engine.emitEvent(TaskEventMask(1<<30), task, nil)
	engine.emitEvent(TaskEventDone|TaskEventProgress, task, nil)
	engine.SubscribeTaskEvents(0, record)
	engine.emitEvent(TaskEventProgress, task, nil)
	engine.SubscribeTaskEvents(AllTaskEventMask, nil)
	engine.emitEvent(TaskEventProgress, task, nil)

	// Existing subscriber remains admitted for this event, may replace the
	// subscriber without holding eventMu, and may panic without poisoning
	// later events. No change in callback or lock scope is permitted.
	engine.SubscribeTaskEvents(AllTaskEventMask, func(payload string) {
		record(payload)
		engine.SubscribeTaskEvents(TaskEventProgress, record)
		panic("fixture listener panic")
	})
	event := expected
	event.Type = "task.start"
	engine.emitEvent(TaskEventStart, task, nil)
	want = append(want, eventLiteralExpected(t, event))
	engine.emitEvent(TaskEventDone, task, nil) // ignored by replacement mask
	event.Type = "task.progress"
	engine.emitEvent(TaskEventProgress, task, nil)
	want = append(want, eventLiteralExpected(t, event))

	if len(wire) != len(want) || len(wire) != 8 {
		t.Fatalf("got %d callbacks, want %d", len(wire), len(want))
	}
	for i, got := range wire {
		if got != want[i] {
			t.Fatalf("control %d got %q, want %q", i, got, want[i])
		}
	}
	return len(wire), fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(wire, "\n"))))
}

func TestEventLiteralControlWork(t *testing.T) {
	count, wire := eventLiteralControlFixture(t)
	fmt.Printf("C42_EVENT_CONTROL_WIRE %d %s\n", count, wire)
}

func eventLiteralReceive[T any](t *testing.T, channel <-chan T) T {
	t.Helper()
	select {
	case value := <-channel:
		return value
	case <-time.After(10 * time.Second):
		t.Fatal("timed out waiting for actual concurrent event callback")
		var zero T
		return zero
	}
}

func TestEventLiteralConcurrentReplacement(t *testing.T) {
	video, manga := eventMetadataNormalTasks()
	engine := &Engine{}
	oldEntered := make(chan string, 1)
	oldRelease := make(chan struct{})
	oldDone := make(chan struct{})
	released := false
	defer func() {
		if !released {
			close(oldRelease)
		}
	}()
	engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		oldEntered <- payload
		<-oldRelease
	})
	go func() {
		engine.emitEvent(TaskEventProgress, video, nil)
		close(oldDone)
	}()
	old := eventLiteralReceive(t, oldEntered)

	// Replace a subscriber while its callback is still held. A new event
	// must not wait for the old callback or overwrite its saved wire.
	newWire := make(chan string, 1)
	newDone := make(chan struct{})
	go func() {
		engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
			newWire <- payload
		})
		engine.emitEvent(TaskEventProgress, manga, nil)
		close(newDone)
	}()
	fresh := eventLiteralReceive(t, newWire)
	eventLiteralReceive(t, newDone)
	if old != eventMetadataVideoWire || fresh != eventMetadataMangaWire {
		t.Fatalf("old/new callbacks changed: %q / %q", old, fresh)
	}
	select {
	case <-oldDone:
		t.Fatal("held old callback completed prematurely")
	default:
	}
	close(oldRelease)
	released = true
	eventLiteralReceive(t, oldDone)
	if old != eventMetadataVideoWire || fresh != eventMetadataMangaWire {
		t.Fatal("prior wire changed after both callbacks returned")
	}
}

var eventLiteralAllocationSink string

func TestEventLiteralAllocationWork(t *testing.T) {
	video, manga := eventMetadataNormalTasks()
	for _, row := range []struct {
		name string
		task *Task
		mask TaskEventMask
		want string
	}{
		{"video", video, TaskEventProgress, eventMetadataVideoWire},
		{"manga", manga, TaskEventProgress, eventMetadataMangaWire},
		{"ignored", video, TaskEventDone, "no-callback"},
	} {
		// Actual optimized Go allocator measurement on the complete
		// emitEvent -> JSON -> callback path. Warm the ordinary encoder
		// outside timed allocations, retain the callback string to keep
		// its escaping lifetime, not merely the enum computation.
		result := testing.Benchmark(func(b *testing.B) {
			engine := &Engine{}
			eventLiteralAllocationSink = "no-callback"
			engine.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
				eventLiteralAllocationSink = payload
			})
			engine.emitEvent(row.mask, row.task, nil)
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				engine.emitEvent(row.mask, row.task, nil)
			}
			b.StopTimer()
			if eventLiteralAllocationSink != row.want {
				b.Fatalf("unexpected callback for %s: %q", row.name, eventLiteralAllocationSink)
			}
		})
		fmt.Printf("C42_EVENT_ALLOC %s %d %d\n", row.name, result.AllocsPerOp(), result.AllocedBytesPerOp())
	}
}
