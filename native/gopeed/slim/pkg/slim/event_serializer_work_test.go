package slim

import (
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
)

// Exercise the actual Engine.emitEvent at exact JSON length boundaries,
// including empty optional fields and maximal escaping. Earlier callback
// strings stay live until all later emissions have completed.
func eventSerializerSizeFixture(t *testing.T) (count, bytes int, digest string) {
	t.Helper()
	limits := []int{
		64, 65, 79, 80, 81, 95, 96, 97, 111, 112, 113,
		127, 128, 129, 143, 144, 145, 159, 160, 161, 175, 176, 177,
		191, 192, 193, 223, 224, 225, 239, 240, 241, 255, 256, 257,
		287, 288, 289, 319, 320, 321, 383, 384, 385, 511, 512, 513,
		767, 768, 769, 1023, 1024, 1025, 1535, 1536, 1537,
		2047, 2048, 2049, 4095, 4096, 4097,
	}
	e := &Engine{}
	var actual, want []string
	e.SubscribeTaskEvents(AllTaskEventMask, func(payload string) {
		actual = append(actual, payload)
	})
	marshal := func(event TaskEvent) string {
		t.Helper()
		raw, err := json.Marshal(event)
		if err != nil {
			t.Fatal(err)
		}
		return string(raw)
	}

	// The stock wire always includes taskId, even when it is empty, and
	// omits all other absent fields. Choose IDs to hit exact wire lengths.
	empty := TaskEvent{Type: "task.progress"}
	baseLen := len(marshal(empty))
	e.emitEvent(TaskEventProgress, &Task{}, nil)
	want = append(want, marshal(empty))
	for _, size := range limits {
		if size < baseLen {
			t.Fatalf("boundary %d is below empty wire length %d", size, baseLen)
		}
		id := strings.Repeat("x", size-baseLen)
		event := TaskEvent{Type: "task.progress", TaskID: id}
		raw := marshal(event)
		if len(raw) != size {
			t.Fatalf("fixture wire length %d, want %d", len(raw), size)
		}
		e.emitEvent(TaskEventProgress, &Task{ID: id}, nil)
		want = append(want, raw)
	}

	// All static fields, escaped control characters, HTML-escaped characters,
	// invalid UTF-8 bytes, and line separators, plus payloads of differing
	// lengths. An optional field's empty value must still be omitted.
	const special = "雪<&>\x00\xff\xfe\t\r\n\u2028\u2029\"\\"
	for _, n := range []int{1, 2, 7, 15, 31, 63, 127} {
		id := fmt.Sprintf("edge-%d", n)
		name := "filename-" + strings.Repeat(special, n)
		title := "title-" + strings.Repeat(special, n+1)
		group := "group-" + special
		groupName := "chapter-" + strings.Repeat(special, n)
		task := eventMetadataTask(id, name, map[string]string{
			"aw_display_name": title,
			"aw_group_id":     group,
			"aw_group_name":   groupName,
			"aw_group_total":  "17",
		})
		event := TaskEvent{
			Type: "task.error", TaskID: id, Name: name, DisplayName: title,
			GroupID: group, GroupName: groupName, GroupTotal: 17,
			Error: "failure-" + strings.Repeat(special, n),
		}
		e.emitEvent(TaskEventError, task, errors.New(event.Error))
		want = append(want, marshal(event))

		// Emit the same task again with an absent error field. Avoid
		// accidental omission/inclusion or newline differences.
		event.Type, event.Error = "task.done", ""
		e.emitEvent(TaskEventDone, task, nil)
		want = append(want, marshal(event))
	}

	// A listener that has not been admitted must not serialize anything.
	e.emitEvent(TaskEventProgress, nil, nil)
	e.emitEvent(TaskEventProgress|TaskEventStart, &Task{}, nil)
	e.SubscribeTaskEvents(0, func(payload string) {
		t.Errorf("disabled listener unexpectedly got %q", payload)
	})
	e.emitEvent(TaskEventProgress, &Task{}, nil)
	if len(actual) != len(want) {
		t.Fatalf("got %d callbacks, want %d", len(actual), len(want))
	}
	for index, value := range actual {
		if value != want[index] || strings.HasSuffix(value, "\n") {
			t.Fatalf("exact retained Marshal wire changed at %d: got %q, want %q", index, value, want[index])
		}
		bytes += len(value)
	}
	return len(actual), bytes, fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(actual, "\n"))))
}

func TestEventSerializerSizeWork(t *testing.T) {
	count, bytes, digest := eventSerializerSizeFixture(t)
	fmt.Printf("C43_EVENT_SIZE_WIRE %d %d %s\n", count, bytes, digest)
}

// Reentrant calls must keep the old callback's already delivered string
// independent of a second complete serialization on the same engine.
// The old listener is captured under the existing lock; it may be called
// concurrently and replaced (C42), but its wire remains immutable.
func eventSerializerReentrantFixture(t *testing.T) (count, bytes int, digest string) {
	t.Helper()
	video, manga := eventMetadataNormalTasks()
	e := &Engine{}
	var actual []string
	nested := false
	// The outer progress string survives two nested callbacks before
	// being consumed again inside its own listener invocation.
	var afterNested string
	e.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		actual = append(actual, payload)
		if !nested {
			nested = true
			e.emitEvent(TaskEventProgress, manga, nil)
			e.emitEvent(TaskEventProgress, video, nil)
			afterNested = payload
		}
	})
	e.emitEvent(TaskEventProgress, video, nil)
	e.emitEvent(TaskEventProgress, manga, nil)
	want := []string{
		eventMetadataVideoWire, eventMetadataMangaWire,
		eventMetadataVideoWire, eventMetadataMangaWire,
	}
	if len(actual) != len(want) || afterNested != eventMetadataVideoWire {
		t.Fatalf("reentrant callback retention failed: %q", actual)
	}
	for i, payload := range actual {
		if payload != want[i] {
			t.Fatalf("reentrant callback %d got %q, want %q", i, payload, want[i])
		}
		bytes += len(payload)
	}
	return len(actual), bytes, fmt.Sprintf("%x", sha256.Sum256([]byte(strings.Join(actual, "\n"))))
}

func TestEventSerializerReentrantWork(t *testing.T) {
	count, bytes, digest := eventSerializerReentrantFixture(t)
	fmt.Printf("C43_EVENT_REENTRANT_WIRE %d %d %s\n", count, bytes, digest)
}

func TestEventSerializerConcurrentEmit(t *testing.T) {
	video, manga := eventMetadataNormalTasks()
	e := &Engine{}
	var mu sync.Mutex
	var actual []string
	e.SubscribeTaskEvents(TaskEventProgress, func(payload string) {
		mu.Lock()
		actual = append(actual, payload)
		mu.Unlock()
	})
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for j := 0; j < 128; j++ {
				e.emitEvent(TaskEventProgress, video, nil)
				e.emitEvent(TaskEventProgress, manga, nil)
			}
		}()
	}
	wg.Wait()
	var videoCount, mangaCount int
	for _, payload := range actual {
		switch payload {
		case eventMetadataVideoWire:
			videoCount++
		case eventMetadataMangaWire:
			mangaCount++
		default:
			t.Fatalf("concurrent/retained wire changed: %q", payload)
		}
	}
	if videoCount != 1024 || mangaCount != 1024 {
		t.Fatalf("concurrent counts %d/%d, want 1024/1024", videoCount, mangaCount)
	}
	fmt.Printf("C43_EVENT_CONCURRENT %d %d\n", videoCount, mangaCount)
}

var eventSerializerAllocationSink string

func TestEventSerializerAllocationWork(t *testing.T) {
	video, manga := eventMetadataNormalTasks()
	// A larger, escaped but realistic group/error wire. Build the input
	// before entering the timed allocator measurement.
	const special = "雪<&>\x00\xff\xfe\t\r\n\u2028\u2029\"\\"
	largeName := "filename-" + strings.Repeat(special, 15)
	largeTask := eventMetadataTask("large", largeName, map[string]string{
		"aw_display_name": "title-" + strings.Repeat(special, 16),
		"aw_group_id":     "group",
		"aw_group_name":   "chapter-" + strings.Repeat(special, 8),
		"aw_group_total":  "17",
	})
	largeError := errors.New("failure-" + strings.Repeat(special, 8))
	largeWant, err := json.Marshal(TaskEvent{
		Type: "task.error", TaskID: "large", Name: largeName,
		DisplayName: "title-" + strings.Repeat(special, 16),
		GroupID: "group", GroupName: "chapter-" + strings.Repeat(special, 8),
		GroupTotal: 17, Error: largeError.Error(),
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, row := range []struct {
		name    string
		task    *Task
		mask    TaskEventMask
		err     error
		want    string
		ignored bool
	}{
		{name: "video", task: video, mask: TaskEventProgress, want: eventMetadataVideoWire},
		{name: "manga", task: manga, mask: TaskEventProgress, want: eventMetadataMangaWire},
		{name: "large", task: largeTask, mask: TaskEventError, err: largeError, want: string(largeWant)},
		{name: "tiny", task: &Task{}, mask: TaskEventProgress, want: `{"type":"task.progress","taskId":""}`},
		{name: "ignored", task: video, mask: TaskEventProgress, want: "no-callback", ignored: true},
	} {
		result := testing.Benchmark(func(b *testing.B) {
			engine := &Engine{}
			eventSerializerAllocationSink = "no-callback"
			mask := AllTaskEventMask
			if row.ignored {
				mask = TaskEventDone
			}
			engine.SubscribeTaskEvents(mask, func(payload string) {
				eventSerializerAllocationSink = payload
			})
			// Warm encoding outside measurement, then exercise only the
			// real emit -> encoding -> escaping listener string path.
			engine.emitEvent(row.mask, row.task, row.err)
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				engine.emitEvent(row.mask, row.task, row.err)
			}
			b.StopTimer()
			if eventSerializerAllocationSink != row.want {
				b.Fatalf("unexpected callback for %s: %q", row.name, eventSerializerAllocationSink)
			}
		})
		wireBytes := len(row.want)
		if row.ignored {
			wireBytes = 0
		}
		fmt.Printf("C43_EVENT_ALLOC %s %d %d %d\n", row.name, result.AllocsPerOp(), result.AllocedBytesPerOp(), wireBytes)
	}
}
