package slim

import (
	"bytes"
	"crypto/sha256"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
	fhttp "github.com/GopeedLab/gopeed/pkg/protocol/http"
)

func waitForStatus(t *testing.T, eng *Engine, id string, want ...base.Status) *TaskRuntimeStatus {
	t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for time.Now().Before(deadline) {
		st, err := eng.RuntimeStatus(id)
		if err == nil {
			for _, w := range want {
				if st.Status == w {
					return st
				}
			}
		}
		time.Sleep(50 * time.Millisecond)
	}
	st, err := eng.RuntimeStatus(id)
	t.Fatalf("timed out waiting for %v (last status=%+v err=%v)", want, st, err)
	return nil
}

func makePayload(size int) []byte {
	b := make([]byte, size)
	state := uint32(0x13579bdf)
	for i := range b {
		state = state*1664525 + 1013904223
		b[i] = byte(state >> 16)
	}
	return b
}

func serveRangeSlow(t *testing.T, payload []byte, etag string) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Accept-Ranges", "bytes")
		w.Header().Set("ETag", etag)
		w.Header().Set("Content-Type", "application/octet-stream")
		start, end := 0, len(payload)-1
		if rng := r.Header.Get("Range"); rng != "" {
			var s, e int
			if n, _ := fmt.Sscanf(rng, "bytes=%d-%d", &s, &e); n >= 1 {
				start = s
				if n == 2 && e < end {
					end = e
				}
			}
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, len(payload)))
			w.WriteHeader(http.StatusPartialContent)
		}
		w.Header().Set("Content-Length", fmt.Sprintf("%d", end-start+1))
		if r.Method == http.MethodHead {
			return
		}
		fl, _ := w.(http.Flusher)
		for off := start; off <= end; off += 32 * 1024 {
			hi := off + 32*1024
			if hi > end+1 {
				hi = end + 1
			}
			if _, err := w.Write(payload[off:hi]); err != nil {
				return
			}
			if fl != nil {
				fl.Flush()
			}
			time.Sleep(15 * time.Millisecond)
		}
	}))
}

func TestHTTPBoltPauseRestartResume(t *testing.T) {
	payload := makePayload(1 * 1024 * 1024)
	wantHash := sha256.Sum256(payload)
	etag := fmt.Sprintf(`"%x"`, wantHash[:8])
	srv := serveRangeSlow(t, payload, etag)
	defer srv.Close()

	storeDir := filepath.Join(t.TempDir(), "store")
	outDir := filepath.Join(t.TempDir(), "out")

	eng, err := NewEngine(&StartConfig{
		Storage:         StorageBolt,
		StorageDir:      storeDir,
		RefreshInterval: 50,
	})
	if err != nil {
		t.Fatal(err)
	}

	id, err := eng.CreateDirect(&base.Request{
		URL:    srv.URL + "/ep.mp4",
		Labels: map[string]string{"aw_task_id": "aw_test_1"},
	}, &base.Options{
		Path:  outDir,
		Name:  "ep.mp4",
		Extra: &fhttp.OptsExtra{Connections: 2},
	})
	if err != nil {
		t.Fatal(err)
	}

	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		st, _ := eng.RuntimeStatus(id)
		if st != nil && st.Downloaded > 0 {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if err := eng.Pause(&TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	paused := waitForStatus(t, eng, id, base.DownloadStatusPause)
	if paused.Downloaded <= 0 {
		t.Fatalf("expected partial bytes before stop, got %d", paused.Downloaded)
	}
	// Stop engine (closes bbolt) and restart fresh from disk.
	eng.Stop()

	eng2, err := NewEngine(&StartConfig{
		Storage:         StorageBolt,
		StorageDir:      storeDir,
		RefreshInterval: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer eng2.Stop()

	restored := eng2.GetTask(id)
	if restored == nil {
		t.Fatalf("task %s missing after restart", id)
	}
	if restored.Status != base.DownloadStatusPause {
		t.Fatalf("expected paused after restart, got %s", restored.Status)
	}
	if restored.Meta == nil || restored.Meta.Req == nil || restored.Meta.Req.Labels["aw_task_id"] != "aw_test_1" {
		t.Fatalf("labels not preserved across restart: %+v", restored.Meta)
	}
	if err := eng2.Continue(&TaskFilter{IDs: []string{id}}); err != nil {
		t.Fatal(err)
	}
	waitForStatus(t, eng2, id, base.DownloadStatusDone)

	got, err := os.ReadFile(filepath.Join(outDir, "ep.mp4"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, payload) {
		t.Fatalf("payload mismatch: len=%d want=%d", len(got), len(payload))
	}
}

func TestHLSVodDownload(t *testing.T) {
	seg0 := bytes.Repeat([]byte{0x47, 0x01, 0x02, 0x03}, 1024)
	seg1 := bytes.Repeat([]byte{0x47, 0x04, 0x05, 0x06}, 1024)
	seg2 := bytes.Repeat([]byte{0x47, 0x07, 0x08, 0x09}, 1024)
	var want bytes.Buffer
	want.Write(seg0)
	want.Write(seg1)
	want.Write(seg2)

	mux := http.NewServeMux()
	mux.HandleFunc("/stream.m3u8", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/vnd.apple.mpegurl")
		_, _ = fmt.Fprint(w, "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\nseg0.ts\n#EXTINF:4.0,\nseg1.ts\n#EXTINF:4.0,\nseg2.ts\n#EXT-X-ENDLIST\n")
	})
	mux.HandleFunc("/seg0.ts", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(seg0) })
	mux.HandleFunc("/seg1.ts", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(seg1) })
	mux.HandleFunc("/seg2.ts", func(w http.ResponseWriter, r *http.Request) { _, _ = w.Write(seg2) })
	srv := httptest.NewServer(mux)
	defer srv.Close()

	outDir := filepath.Join(t.TempDir(), "hls_out")
	eng, err := NewEngine(&StartConfig{
		Storage:         StorageMem,
		RefreshInterval: 50,
	})
	if err != nil {
		t.Fatal(err)
	}
	defer eng.Stop()

	id, err := eng.CreateDirect(&base.Request{URL: srv.URL + "/stream.m3u8"}, &base.Options{
		Path: outDir,
		Name: "episode.ts",
	})
	if err != nil {
		t.Fatal(err)
	}
	task := eng.GetTask(id)
	if task.Protocol != "hls" {
		t.Fatalf("expected protocol hls, got %s", task.Protocol)
	}
	waitForStatus(t, eng, id, base.DownloadStatusDone)

	got, err := os.ReadFile(filepath.Join(outDir, "episode.ts"))
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(got, want.Bytes()) {
		t.Fatalf("HLS merged output mismatch: len=%d want=%d", len(got), want.Len())
	}
}

func TestEventMetadataStripsHashAndDerivesMangaGroup(t *testing.T) {
	if got := stripDownloadHashSuffix("Shuiro no Kamen 012 1080p-658bb3abcdef.mp4"); got != "Shuiro no Kamen 012 1080p.mp4" {
		t.Fatalf("unexpected stripped name: %q", got)
	}
	if got := stripDownloadHashSuffix("Episode 2026-1080.mp4"); got != "Episode 2026-1080.mp4" {
		t.Fatalf("unexpectedly modified normal name: %q", got)
	}

	legacy := &Task{
		ID: "gp_legacy",
		Meta: &fetcher.FetcherMeta{
			Req: &base.Request{
				Labels: map[string]string{
					"aw_task_id": "aw_v2_manga_abcdef0123456789abcdef0123456789_g1_p0004",
				},
			},
			Opts: &base.Options{Name: "0004.jpg"},
		},
	}
	ev := TaskEvent{Type: "task.start", TaskID: legacy.ID}
	populateEventMetadata(&ev, legacy)
	if ev.GroupID != "aw_v2_manga_abcdef0123456789abcdef0123456789_g1" {
		t.Fatalf("expected derived GroupID, got %q", ev.GroupID)
	}
	if ev.DisplayName != "0004.jpg" {
		t.Fatalf("expected DisplayName 0004.jpg, got %q", ev.DisplayName)
	}

	labeled := &Task{
		ID: "gp_ep",
		Meta: &fetcher.FetcherMeta{
			Req: &base.Request{
				Labels: map[string]string{
					"aw_task_id":      "aw_v2_dl_658bb3abcdef00000000000000000001_g1",
					"aw_display_name": "Shuiro no Kamen 012 1080p.mp4",
				},
			},
			Opts: &base.Options{Name: "Shuiro no Kamen 012 1080p-658bb3abcdef.mp4"},
		},
	}
	ev2 := TaskEvent{Type: "task.start", TaskID: labeled.ID}
	populateEventMetadata(&ev2, labeled)
	if ev2.DisplayName != "Shuiro no Kamen 012 1080p.mp4" {
		t.Fatalf("expected clean DisplayName, got %q", ev2.DisplayName)
	}
	if ev2.GroupID != "" {
		t.Fatalf("expected empty GroupID for episode, got %q", ev2.GroupID)
	}
}
