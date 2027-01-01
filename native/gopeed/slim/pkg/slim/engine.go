// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package slim

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/GopeedLab/gopeed/internal/controller"
	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/internal/protocol/hls"
	internalhttp "github.com/GopeedLab/gopeed/internal/protocol/http"
	"github.com/GopeedLab/gopeed/internal/tempfiles"
	"github.com/GopeedLab/gopeed/pkg/base"
	fhttp "github.com/GopeedLab/gopeed/pkg/protocol/http"
	gonanoid "github.com/matoous/go-nanoid/v2"
)

const (
	bucketTask   = "task"
	bucketSave   = "save"
	bucketConfig = "config"
	configKey    = "config"

	speedWindow = 3 * time.Second
)

type Engine struct {
	startCfg        *StartConfig
	refreshInterval time.Duration
	storage         Storage
	tempFiles       *tempfiles.Scope
	managers        []fetcher.FetcherManager
	managerByName   map[string]fetcher.FetcherManager

	cfgMu  sync.RWMutex
	config *base.DownloaderStoreConfig

	tasksMu sync.RWMutex
	tasks   map[string]*Task

	eventMu       sync.RWMutex
	eventMask     TaskEventMask
	eventListener TaskEventListener

	stopOnce sync.Once
	closed   bool
	closeMu  sync.RWMutex
	wg       sync.WaitGroup
}

func NewEngine(cfg *StartConfig) (*Engine, error) {
	if cfg == nil {
		cfg = &StartConfig{}
	}
	cfgCopy := *cfg
	cfgCopy.Init()

	var store Storage
	switch cfgCopy.Storage {
	case StorageMem:
		store = NewMemStorage()
	default:
		boltStore, err := NewBoltStorage(cfgCopy.StorageDir)
		if err != nil {
			return nil, fmt.Errorf("open gopeed storage: %w", err)
		}
		store = boltStore
	}
	if err := store.Setup([]string{bucketTask, bucketSave, bucketConfig}); err != nil {
		_ = store.Close()
		return nil, fmt.Errorf("setup gopeed storage: %w", err)
	}

	// Register HLS BEFORE HTTP: routing picks the first matching filter,
	// and HTTP claims every http(s) URL.
	hlsMgr := &hls.FetcherManager{}
	httpMgr := &internalhttp.FetcherManager{}
	managers := []fetcher.FetcherManager{hlsMgr, httpMgr}
	managerByName := map[string]fetcher.FetcherManager{
		hlsMgr.Name():  hlsMgr,
		httpMgr.Name(): httpMgr,
	}

	dlCfg := &base.DownloaderStoreConfig{}
	if ok, err := store.Get(bucketConfig, configKey, dlCfg); err != nil || !ok {
		dlCfg = &base.DownloaderStoreConfig{}
	}
	if cfgCopy.DownloadConfig != nil {
		mergeConfig(dlCfg, cfgCopy.DownloadConfig)
	}
	normalizeConfig(dlCfg, managers)
	_ = store.Put(bucketConfig, configKey, dlCfg)

	e := &Engine{
		startCfg:        &cfgCopy,
		refreshInterval: time.Duration(cfgCopy.RefreshInterval) * time.Millisecond,
		storage:         store,
		tempFiles:       &tempfiles.Scope{},
		managers:        managers,
		managerByName:   managerByName,
		config:          dlCfg,
		tasks:           make(map[string]*Task),
	}

	if err := e.loadPersistedTasks(); err != nil {
		_ = store.Close()
		return nil, err
	}
	return e, nil
}

func normalizeConfig(cfg *base.DownloaderStoreConfig, managers []fetcher.FetcherManager) {
	if cfg.MaxRunning <= 0 {
		cfg.MaxRunning = 5
	}
	if cfg.ProtocolConfig == nil {
		cfg.ProtocolConfig = make(map[string]any)
	}
	for _, fm := range managers {
		if _, ok := cfg.ProtocolConfig[fm.Name()]; !ok {
			cfg.ProtocolConfig[fm.Name()] = fm.DefaultConfig()
		}
	}
}

func mergeConfig(dst, patch *base.DownloaderStoreConfig) {
	if patch == nil {
		return
	}
	if patch.DownloadDir != "" {
		dst.DownloadDir = patch.DownloadDir
	}
	if patch.MaxRunning > 0 {
		dst.MaxRunning = patch.MaxRunning
	}
	if patch.Proxy != nil {
		dst.Proxy = patch.Proxy
	}
	if len(patch.ProtocolConfig) > 0 {
		if dst.ProtocolConfig == nil {
			dst.ProtocolConfig = make(map[string]any)
		}
		for k, v := range patch.ProtocolConfig {
			dst.ProtocolConfig[k] = v
		}
	}
}

func (e *Engine) loadPersistedTasks() error {
	var list []*Task
	if err := e.storage.List(bucketTask, &list); err != nil {
		return fmt.Errorf("load persisted tasks: %w", err)
	}
	for _, t := range list {
		if t == nil || t.ID == "" {
			continue
		}
		if t.Progress == nil {
			t.Progress = &Progress{}
		}
		if t.Status == base.DownloadStatusRunning || t.Status == base.DownloadStatusWait {
			t.Status = base.DownloadStatusPause
			t.Progress.Speed = 0
		}
		if fm, ok := e.managerByName[t.Protocol]; ok {
			t.manager = fm
		} else if t.Meta != nil && t.Meta.Req != nil {
			t.manager = e.matchManager(t.Meta.Req.URL)
			if t.manager != nil {
				t.Protocol = t.manager.Name()
			}
		}
		e.parseTaskExtras(t)
		e.tasks[t.ID] = t
	}
	return nil
}

func (e *Engine) matchManager(rawURL string) fetcher.FetcherManager {
	for _, fm := range e.managers {
		for _, filter := range fm.Filters() {
			if filter.Match(rawURL) {
				return fm
			}
		}
	}
	return nil
}

func (e *Engine) newController(protocolName string) *controller.Controller {
	return &controller.Controller{
		TempFiles: e.tempFiles,
		TempDir:   e.startCfg.TempDir,
		GetConfig: func(v any) {
			e.cfgMu.RLock()
			rawCfg := e.config.ProtocolConfig[protocolName]
			e.cfgMu.RUnlock()
			if rawCfg == nil {
				return
			}
			data, err := json.Marshal(rawCfg)
			if err != nil {
				return
			}
			_ = json.Unmarshal(data, v)
		},
		GetProxy: func(requestProxy *base.RequestProxy) func(*http.Request) (*url.URL, error) {
			if requestProxy != nil {
				return requestProxy.ToHandler()
			}
			e.cfgMu.RLock()
			globalProxy := e.config.Proxy
			e.cfgMu.RUnlock()
			if globalProxy != nil && globalProxy.Enable {
				return (&base.RequestProxy{
					Mode:   base.RequestProxyModeCustom,
					Scheme: globalProxy.Scheme,
					Host:   globalProxy.Host,
					Usr:    globalProxy.Usr,
					Pwd:    globalProxy.Pwd,
				}).ToHandler()
			}
			return nil
		},
		FileController: &controller.DefaultFileController{},
	}
}

func (e *Engine) parseTaskExtras(t *Task) {
	if t.Meta == nil {
		t.Meta = &fetcher.FetcherMeta{}
	}
	if t.Meta.Opts == nil {
		t.Meta.Opts = &base.Options{}
	}
	if t.Protocol == "http" {
		if t.Meta.Req != nil {
			_ = base.ParseReqExtra[fhttp.ReqExtra](t.Meta.Req)
		}
		_ = base.ParseOptExtra[fhttp.OptsExtra](t.Meta.Opts)
		if t.Meta.Opts.Extra == nil {
			t.Meta.Opts.Extra = &fhttp.OptsExtra{}
		}
	} else if t.Protocol == "hls" && t.Meta.Req != nil {
		_ = base.ParseReqExtra[hls.ReqExtra](t.Meta.Req)
	}
}

func (e *Engine) buildFetcher(t *Task) (fetcher.Fetcher, error) {
	if t.manager == nil {
		if t.Meta != nil && t.Meta.Req != nil {
			t.manager = e.matchManager(t.Meta.Req.URL)
		}
		if t.manager == nil {
			return nil, ErrUnsupportedProtocol
		}
	}
	e.parseTaskExtras(t)
	// Give the fetcher its own cloned FetcherMeta so Restore/Resolve never
	// mutate task.Meta concurrently with readers holding only task.statusMu.
	fetcherMeta := cloneFetcherMeta(t.Meta)
	var f fetcher.Fetcher
	tmpl, restoreFn := t.manager.Restore()
	if tmpl != nil && restoreFn != nil {
		ok, err := e.storage.Get(bucketSave, t.ID, tmpl)
		if err == nil && ok {
			f = restoreFn(fetcherMeta, tmpl)
		}
	}
	if f == nil {
		f = t.manager.Build()
	}
	f.Setup(e.newController(t.manager.Name()))
	f.Meta().Req = fetcherMeta.Req
	f.Meta().Res = fetcherMeta.Res
	f.Meta().Opts = fetcherMeta.Opts
	return f, nil
}

func cloneFetcherMeta(src *fetcher.FetcherMeta) *fetcher.FetcherMeta {
	if src == nil {
		return &fetcher.FetcherMeta{}
	}
	raw, err := json.Marshal(src)
	if err != nil {
		return &fetcher.FetcherMeta{Req: src.Req, Res: src.Res, Opts: src.Opts}
	}
	var cp fetcher.FetcherMeta
	if err := json.Unmarshal(raw, &cp); err != nil {
		return &fetcher.FetcherMeta{Req: src.Req, Res: src.Res, Opts: src.Opts}
	}
	if cp.Req != nil && src.Req != nil {
		cp.Req.Extra = src.Req.Extra
	}
	if cp.Opts != nil && src.Opts != nil {
		cp.Opts.Extra = src.Opts.Extra
	}
	return &cp
}

func cloneResource(src *base.Resource) *base.Resource {
	if src == nil {
		return nil
	}
	raw, err := json.Marshal(src)
	if err != nil {
		return src
	}
	var cp base.Resource
	if err := json.Unmarshal(raw, &cp); err != nil {
		return src
	}
	return &cp
}

func (e *Engine) CreateDirect(req *base.Request, opts *base.Options) (string, error) {
	e.closeMu.RLock()
	defer e.closeMu.RUnlock()
	if e.closed {
		return "", errors.New("engine is closed")
	}
	if req == nil || req.URL == "" {
		return "", errors.New("url is required")
	}
	fm := e.matchManager(req.URL)
	if fm == nil {
		return "", ErrUnsupportedProtocol
	}
	if opts == nil {
		opts = &base.Options{}
	}
	if opts.Path == "" {
		e.cfgMu.RLock()
		opts.Path = e.config.DownloadDir
		e.cfgMu.RUnlock()
	}
	id, err := gonanoid.New()
	if err != nil {
		return "", err
	}
	now := time.Now()
	task := &Task{
		ID:       id,
		Protocol: fm.Name(),
		Meta: &fetcher.FetcherMeta{
			Req:  req,
			Opts: opts,
		},
		Status:    base.DownloadStatusReady,
		Progress:  &Progress{},
		CreatedAt: now,
		UpdatedAt: now,
		manager:   fm,
	}
	e.parseTaskExtras(task)
	if task.Protocol == "http" {
		if err := base.ParseReqExtra[fhttp.ReqExtra](task.Meta.Req); err != nil {
			return "", err
		}
		if err := base.ParseOptExtra[fhttp.OptsExtra](task.Meta.Opts); err != nil {
			return "", err
		}
	} else if task.Protocol == "hls" {
		if err := base.ParseReqExtra[hls.ReqExtra](task.Meta.Req); err != nil {
			return "", err
		}
	}

	e.tasksMu.Lock()
	e.tasks[task.ID] = task
	e.tasksMu.Unlock()

	e.persistTask(task)
	e.enqueueOrStart(task)
	return task.ID, nil
}

func (e *Engine) CreateDirectBatchWithResult(batch *base.CreateTaskBatch) (*CreateTaskBatchResult, error) {
	if batch == nil || len(batch.Reqs) == 0 {
		return nil, errors.New("reqs required")
	}
	ids := make([]string, 0, len(batch.Reqs))
	for _, item := range batch.Reqs {
		if item == nil || item.Req == nil {
			continue
		}
		opts := item.Opts
		if opts == nil && batch.Opts != nil {
			cp := *batch.Opts
			opts = &cp
		}
		id, err := e.CreateDirect(item.Req, opts)
		if err != nil {
			return nil, err
		}
		ids = append(ids, id)
	}
	return &CreateTaskBatchResult{TaskIDs: ids}, nil
}

func (e *Engine) Patch(id string, req *base.Request, opts *base.Options) error {
	task := e.GetTaskRef(id)
	if task == nil || task.deleted.Load() {
		return ErrTaskNotFound
	}
	task.mu.Lock()
	defer task.mu.Unlock()
	if task.deleted.Load() {
		return ErrTaskNotFound
	}
	if task.fetcher == nil {
		f, err := e.buildFetcher(task)
		if err != nil {
			return err
		}
		task.fetcher = f
	}
	if err := task.fetcher.Patch(req, opts); err != nil {
		return err
	}
	// Sync updated meta back onto the task.
	task.statusMu.Lock()
	task.Meta.Req = task.fetcher.Meta().Req
	task.Meta.Res = cloneResource(task.fetcher.Meta().Res)
	task.Meta.Opts = task.fetcher.Meta().Opts
	task.UpdatedAt = time.Now()
	task.statusMu.Unlock()

	e.persistFetcherSnapshot(task, task.fetcher)
	e.persistTask(task)
	return nil
}

func (e *Engine) Pause(filter *TaskFilter) error {
	for _, task := range e.filterTaskRefs(filter) {
		e.pauseTask(task)
	}
	e.scheduleNext()
	return nil
}

func (e *Engine) pauseTask(task *Task) {
	task.statusMu.Lock()
	if task.deleted.Load() || task.Status == base.DownloadStatusDone || task.Status == base.DownloadStatusPause {
		task.statusMu.Unlock()
		return
	}
	task.runGeneration++
	wasRunning := task.Status == base.DownloadStatusRunning
	task.Status = base.DownloadStatusPause
	if task.Progress != nil {
		task.Progress.Speed = 0
	}
	task.UpdatedAt = time.Now()
	stopTick := task.stopTick
	tickDone := task.tickDone
	task.stopTick = nil
	task.tickDone = nil
	f := task.fetcher
	task.statusMu.Unlock()

	if stopTick != nil {
		close(stopTick)
		if tickDone != nil {
			<-tickDone
		}
	}
	task.mu.Lock()
	if wasRunning && task.fetcher == f && f != nil {
		_ = f.Pause()
		e.persistFetcherSnapshot(task, f)
	}
	task.mu.Unlock()
	e.persistTask(task)
	e.emitEvent(TaskEventPause, task, nil)
}

func (e *Engine) Continue(filter *TaskFilter) error {
	for _, task := range e.filterTaskRefs(filter) {
		task.statusMu.Lock()
		if task.deleted.Load() || task.Status == base.DownloadStatusDone || task.Status == base.DownloadStatusRunning {
			task.statusMu.Unlock()
			continue
		}
		task.Error = nil
		task.UpdatedAt = time.Now()
		task.statusMu.Unlock()
		e.enqueueOrStart(task)
	}
	return nil
}

func (e *Engine) Delete(filter *TaskFilter, force bool) error {
	for _, task := range e.filterTaskRefs(filter) {
		e.deleteTask(task, force)
	}
	e.scheduleNext()
	return nil
}

func (e *Engine) deleteTask(task *Task, force bool) {
	task.deleted.Store(true)
	task.statusMu.Lock()
	task.runGeneration++
	stopTick := task.stopTick
	tickDone := task.tickDone
	task.stopTick = nil
	task.tickDone = nil
	f := task.fetcher
	task.fetcher = nil
	task.statusMu.Unlock()

	if stopTick != nil {
		close(stopTick)
		if tickDone != nil {
			<-tickDone
		}
	}

	var targetPath string
	if force {
		targetPath = taskTargetPath(task)
	}

	task.mu.Lock()
	if f != nil {
		_ = f.Close()
	}
	task.mu.Unlock()

	e.tasksMu.Lock()
	delete(e.tasks, task.ID)
	e.tasksMu.Unlock()

	_ = e.storage.Delete(bucketSave, task.ID)
	_ = e.storage.Delete(bucketTask, task.ID)

	if force && targetPath != "" {
		_ = os.RemoveAll(targetPath)
	}
	e.emitEvent(TaskEventDelete, task, nil)
}

func taskTargetPath(task *Task) string {
	if task.Meta == nil {
		return ""
	}
	if task.Meta.Res != nil {
		if task.Meta.Res.Name != "" {
			return task.Meta.FolderPath()
		}
		if len(task.Meta.Res.Files) > 0 && task.Meta.Res.Files[0] != nil {
			return task.Meta.SingleFilepath()
		}
	}
	if task.Meta.Opts != nil && task.Meta.Opts.Path != "" && task.Meta.Opts.Name != "" {
		return filepath.Join(task.Meta.Opts.Path, task.Meta.Opts.Name)
	}
	return ""
}

func (e *Engine) enqueueOrStart(task *Task) {
	e.closeMu.RLock()
	if e.closed {
		e.closeMu.RUnlock()
		return
	}
	e.closeMu.RUnlock()

	if e.canStartMore() {
		e.startTask(task)
		return
	}
	task.statusMu.Lock()
	if !task.deleted.Load() && task.Status != base.DownloadStatusDone && task.Status != base.DownloadStatusRunning {
		task.Status = base.DownloadStatusWait
		task.UpdatedAt = time.Now()
	}
	task.statusMu.Unlock()
	e.persistTask(task)
}

func (e *Engine) canStartMore() bool {
	e.cfgMu.RLock()
	maxRunning := e.config.MaxRunning
	e.cfgMu.RUnlock()
	if maxRunning <= 0 {
		return true
	}
	e.tasksMu.RLock()
	defer e.tasksMu.RUnlock()
	running := 0
	for _, t := range e.tasks {
		t.statusMu.Lock()
		if t.Status == base.DownloadStatusRunning {
			running++
		}
		t.statusMu.Unlock()
	}
	return running < maxRunning
}

func (e *Engine) scheduleNext() {
	e.closeMu.RLock()
	if e.closed {
		e.closeMu.RUnlock()
		return
	}
	e.closeMu.RUnlock()

	e.tasksMu.RLock()
	waiting := make([]*Task, 0)
	for _, t := range e.tasks {
		t.statusMu.Lock()
		if t.Status == base.DownloadStatusWait && !t.deleted.Load() {
			waiting = append(waiting, t)
		}
		t.statusMu.Unlock()
	}
	e.tasksMu.RUnlock()

	// The empty and single-waiter cases already have their final order.
	// Only a real ordering decision needs the reflection-based sort.
	if len(waiting) > 1 {
		sort.Slice(waiting, func(i, j int) bool {
			return waiting[i].CreatedAt.Before(waiting[j].CreatedAt)
		})
	}
	for _, t := range waiting {
		if !e.canStartMore() {
			return
		}
		e.startTask(t)
	}
}

func (e *Engine) startTask(task *Task) {
	task.statusMu.Lock()
	if task.deleted.Load() || task.Status == base.DownloadStatusRunning || task.Status == base.DownloadStatusDone {
		task.statusMu.Unlock()
		return
	}
	task.runGeneration++
	gen := task.runGeneration
	task.Status = base.DownloadStatusRunning
	task.Error = nil
	task.UpdatedAt = time.Now()
	if task.Progress == nil {
		task.Progress = &Progress{}
	}
	stopTick := make(chan struct{})
	tickDone := make(chan struct{})
	task.stopTick = stopTick
	task.tickDone = tickDone
	task.speedSamples = speedSampleWindow{}
	task.lastSampleTime = time.Now()
	task.lastSampleBytes = task.Progress.Downloaded
	task.statusMu.Unlock()

	e.persistTask(task)
	e.emitEvent(TaskEventStart, task, nil)

	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		e.runTask(task, gen, stopTick, tickDone)
	}()
}

func (e *Engine) runTask(task *Task, gen uint64, stopTick, tickDone chan struct{}) {
	task.mu.Lock()
	var f fetcher.Fetcher
	var err error
	if !e.isCurrentGen(task, gen) {
		task.mu.Unlock()
		close(tickDone)
		e.scheduleNext()
		return
	}

	f = task.fetcher
	if f == nil {
		f, err = e.buildFetcher(task)
		if err != nil {
			task.mu.Unlock()
			close(tickDone)
			e.failTask(task, gen, err)
			e.scheduleNext()
			return
		}
		task.statusMu.Lock()
		task.fetcher = f
		task.statusMu.Unlock()
	}

	if task.Meta.Res == nil {
		if err := f.Resolve(f.Meta().Req); err != nil {
			task.mu.Unlock()
			close(tickDone)
			e.failTask(task, gen, err)
			e.scheduleNext()
			return
		}
		if !e.isCurrentGen(task, gen) {
			task.mu.Unlock()
			close(tickDone)
			e.scheduleNext()
			return
		}
		task.statusMu.Lock()
		task.Meta.Res = cloneResource(f.Meta().Res)
		task.UpdatedAt = time.Now()
		task.statusMu.Unlock()
		e.persistTask(task)
	}

	if err := f.Start(); err != nil {
		task.mu.Unlock()
		close(tickDone)
		e.failTask(task, gen, err)
		e.scheduleNext()
		return
	}
	if !e.isCurrentGen(task, gen) {
		_ = f.Pause()
		e.persistFetcherSnapshot(task, f)
		task.mu.Unlock()
		close(tickDone)
		e.scheduleNext()
		return
	}
	task.mu.Unlock()

	e.wg.Add(1)
	go func() {
		defer e.wg.Done()
		e.runProgressTicker(task, f, gen, stopTick, tickDone)
	}()

	// Match upstream Downloader.watch: keep exactly one Wait() watcher per
	// fetcher instance and never hold task.mu while blocked in f.Wait().
	// Pause() leaves f.doneCh empty until the fetcher is resumed and finishes.
	e.ensureWatcher(task, f)
}

func (e *Engine) ensureWatcher(task *Task, f fetcher.Fetcher) {
	task.statusMu.Lock()
	if task.watchedFetcher == f || task.deleted.Load() {
		task.statusMu.Unlock()
		return
	}
	task.watchedFetcher = f
	task.statusMu.Unlock()

	go func() {
		waitErr := f.Wait()

		task.statusMu.Lock()
		if task.watchedFetcher == f {
			task.watchedFetcher = nil
		}
		if task.deleted.Load() || task.fetcher != f || task.Status != base.DownloadStatusRunning {
			task.statusMu.Unlock()
			return
		}
		gen := task.runGeneration
		stopTick := task.stopTick
		tickDone := task.tickDone
		task.stopTick = nil
		task.tickDone = nil
		task.statusMu.Unlock()

		if stopTick != nil {
			close(stopTick)
			if tickDone != nil {
				<-tickDone
			}
		}
		defer e.scheduleNext()

		if !e.isCurrentGen(task, gen) {
			return
		}

		e.sampleProgress(task, f, time.Now())
		if waitErr != nil {
			e.persistFetcherSnapshot(task, f)
			e.failTask(task, gen, waitErr)
			return
		}

		now := time.Now()
		task.statusMu.Lock()
		task.Status = base.DownloadStatusDone
		task.Error = nil
		task.DoneAt = &now
		task.UpdatedAt = now
		if task.Progress != nil {
			task.Progress.Speed = 0
			if task.Meta.Res != nil && task.Meta.Res.Size > 0 {
				task.Progress.Downloaded = task.Meta.Res.Size
			}
		}
		task.statusMu.Unlock()

		_ = e.storage.Delete(bucketSave, task.ID)
		e.persistTask(task)
		e.emitEvent(TaskEventDone, task, nil)
	}()
}

func (e *Engine) runProgressTicker(task *Task, f fetcher.Fetcher, gen uint64, stopTick, tickDone chan struct{}) {
	defer close(tickDone)
	ticker := time.NewTicker(e.refreshInterval)
	defer ticker.Stop()
	lastPersist := time.Now()
	for {
		select {
		case <-stopTick:
			return
		case now := <-ticker.C:
			if !e.isCurrentGen(task, gen) {
				return
			}
			e.sampleProgress(task, f, now)
			if now.Sub(lastPersist) >= 2*time.Second {
				e.persistFetcherSnapshot(task, f)
				e.persistTask(task)
				lastPersist = now
			}
			e.emitEvent(TaskEventProgress, task, nil)
		}
	}
}

func (e *Engine) sampleProgress(task *Task, f fetcher.Fetcher, now time.Time) {
	prog := f.Progress()
	var total int64
	if prog != nil {
		total = prog.TotalDownloaded()
	}
	task.statusMu.Lock()
	defer task.statusMu.Unlock()
	if task.Progress == nil {
		task.Progress = &Progress{}
	}
	elapsed := now.Sub(task.lastSampleTime)
	if elapsed > 0 && total >= task.lastSampleBytes {
		task.Progress.Used += elapsed.Nanoseconds()
	}
	task.Progress.Downloaded = total
	task.speedSamples.push(speedSample{at: now, bytes: total})
	cutoff := now.Add(-speedWindow)
	for task.speedSamples.len() > 2 && task.speedSamples.first().at.Before(cutoff) {
		task.speedSamples.popFirst()
	}
	task.speedSamples.shrinkIfSparse()
	if task.speedSamples.len() >= 2 {
		first := task.speedSamples.first()
		dt := now.Sub(first.at).Seconds()
		if dt > 0 && total >= first.bytes {
			task.Progress.Speed = int64(float64(total-first.bytes) / dt)
		}
	}
	task.lastSampleTime = now
	task.lastSampleBytes = total
	task.UpdatedAt = now
}

func (e *Engine) failTask(task *Task, gen uint64, err error) {
	if !e.isCurrentGen(task, gen) {
		return
	}
	task.statusMu.Lock()
	task.Status = base.DownloadStatusError
	task.Error = newTaskError(err)
	if task.Progress != nil {
		task.Progress.Speed = 0
	}
	task.UpdatedAt = time.Now()
	task.statusMu.Unlock()
	e.persistTask(task)
	e.emitEvent(TaskEventError, task, err)
}

func (e *Engine) isCurrentGen(task *Task, gen uint64) bool {
	task.statusMu.Lock()
	defer task.statusMu.Unlock()
	return !task.deleted.Load() && task.runGeneration == gen && task.Status == base.DownloadStatusRunning
}

func (e *Engine) persistTask(task *Task) {
	if task.deleted.Load() {
		return
	}
	_ = e.storage.Put(bucketTask, task.ID, task.cloneSnapshot())
}

func (e *Engine) persistFetcherSnapshot(task *Task, f fetcher.Fetcher) {
	if task.deleted.Load() || f == nil || task.manager == nil {
		return
	}
	data, err := task.manager.Store(f)
	if err != nil || data == nil {
		return
	}
	_ = e.storage.Put(bucketSave, task.ID, data)
}

func (e *Engine) GetTaskRef(id string) *Task {
	e.tasksMu.RLock()
	defer e.tasksMu.RUnlock()
	return e.tasks[id]
}

func (e *Engine) GetTask(id string) *Task {
	t := e.GetTaskRef(id)
	if t == nil {
		return nil
	}
	return t.cloneSnapshot()
}

func (e *Engine) filterTaskRefs(filter *TaskFilter) []*Task {
	e.tasksMu.RLock()
	defer e.tasksMu.RUnlock()
	// Persisted and newly created tasks are indexed by their immutable ID.
	// A point filter need not visit the archived tasks or allocate their
	// full capacity, but must use the same live deletion/status checks.
	if filter != nil && len(filter.IDs) == 1 {
		t := e.tasks[filter.IDs[0]]
		if t == nil || t.deleted.Load() || t.ID != filter.IDs[0] {
			return []*Task{}
		}
		t.statusMu.Lock()
		st := t.Status
		t.statusMu.Unlock()
		if len(filter.Statuses) > 0 && !slices.Contains(filter.Statuses, st) {
			return []*Task{}
		}
		if len(filter.NotStatuses) > 0 && slices.Contains(filter.NotStatuses, st) {
			return []*Task{}
		}
		return []*Task{t}
	}
	out := make([]*Task, 0, len(e.tasks))
	for _, t := range e.tasks {
		if t.deleted.Load() {
			continue
		}
		if filter != nil {
			if len(filter.IDs) > 0 && !slices.Contains(filter.IDs, t.ID) {
				continue
			}
			t.statusMu.Lock()
			st := t.Status
			t.statusMu.Unlock()
			if len(filter.Statuses) > 0 && !slices.Contains(filter.Statuses, st) {
				continue
			}
			if len(filter.NotStatuses) > 0 && slices.Contains(filter.NotStatuses, st) {
				continue
			}
		}
		out = append(out, t)
	}
	sort.Slice(out, func(i, j int) bool {
		return out[i].CreatedAt.After(out[j].CreatedAt)
	})
	return out
}

func (e *Engine) GetTasksByFilter(filter *TaskFilter) []*Task {
	refs := e.filterTaskRefs(filter)
	// The selection owns its backing slice. When already exact-sized,
	// replace every private ref with its clone instead of allocating a
	// second pointer array. Sparse filters still return a smaller backing
	// array rather than retaining capacity for the whole archive.
	out := refs
	if cap(refs) != len(refs) {
		out = make([]*Task, len(refs))
	}
	for i, t := range refs {
		out[i] = t.cloneSnapshot()
	}
	return out
}

func (e *Engine) RuntimeStatus(id string) (*TaskRuntimeStatus, error) {
	task := e.GetTaskRef(id)
	if task == nil || task.deleted.Load() {
		return nil, ErrTaskNotFound
	}
	task.statusMu.Lock()
	res := &TaskRuntimeStatus{
		Status: task.Status,
		Files:  make([]FileRuntimeStatus, 0),
	}
	if task.Progress != nil {
		res.Used = task.Progress.Used
		res.Speed = task.Progress.Speed
		res.Downloaded = task.Progress.Downloaded
		res.UploadSpeed = task.Progress.UploadSpeed
		res.Uploaded = task.Progress.Uploaded
	}
	f := task.fetcher
	var metaRes *base.Resource
	var optSize int64
	if task.Meta != nil {
		metaRes = task.Meta.Res
		if task.Meta.Opts != nil {
			optSize = task.Meta.Opts.Size
		}
	}
	task.statusMu.Unlock()

	if metaRes != nil {
		res.Total = metaRes.Size
		if f != nil {
			prog := f.Progress()
			for idx, downloaded := range prog {
				if idx < len(metaRes.Files) && metaRes.Files[idx] != nil {
					res.Files = append(res.Files, FileRuntimeStatus{
						Index:      idx,
						Size:       metaRes.Files[idx].Size,
						Downloaded: downloaded,
					})
				}
			}
		}
	} else if task.Protocol == "http" && optSize > 0 {
		res.Total = optSize
	}
	return res, nil
}

func (e *Engine) GetConfig() *base.DownloaderStoreConfig {
	e.cfgMu.RLock()
	defer e.cfgMu.RUnlock()
	raw, err := json.Marshal(e.config)
	if err != nil {
		return &base.DownloaderStoreConfig{}
	}
	var cp base.DownloaderStoreConfig
	_ = json.Unmarshal(raw, &cp)
	return &cp
}

func (e *Engine) PutConfig(patch *base.DownloaderStoreConfig) error {
	e.cfgMu.Lock()
	mergeConfig(e.config, patch)
	normalizeConfig(e.config, e.managers)
	raw, _ := json.Marshal(e.config)
	e.cfgMu.Unlock()

	var cp base.DownloaderStoreConfig
	if err := json.Unmarshal(raw, &cp); err == nil {
		_ = e.storage.Put(bucketConfig, configKey, &cp)
	}
	e.scheduleNext()
	return nil
}

func (e *Engine) SubscribeTaskEvents(mask TaskEventMask, listener TaskEventListener) {
	e.eventMu.Lock()
	defer e.eventMu.Unlock()
	e.eventMask = mask
	e.eventListener = listener
}

var (
	logicalHashSuffixPattern = regexp.MustCompile(`-[0-9a-fA-F]{12}(\.[^./\\]+)?$`)
	mangaPageTaskIDPattern   = regexp.MustCompile(`^(aw_v2_manga_.+)_p\d+$`)
)

func stripDownloadHashSuffix(name string) string {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return ""
	}
	stripped := logicalHashSuffixPattern.ReplaceAllString(trimmed, "$1")
	if stripped == "" {
		return trimmed
	}
	return stripped
}

func populateEventMetadata(ev *TaskEvent, task *Task) {
	task.statusMu.Lock()
	rawName := task.Name()
	// Snapshot only the immutable strings consumed by the event. Keep the
	// name and labels coherent under the same lock, without cloning the map
	// on every progress tick. Formatting still happens after unlocking.
	var displayName, groupID, awTaskID, groupName, groupTotal string
	if task.Meta != nil && task.Meta.Req != nil && len(task.Meta.Req.Labels) > 0 {
		labels := task.Meta.Req.Labels
		displayName = labels["aw_display_name"]
		groupID = labels["aw_group_id"]
		awTaskID = labels["aw_task_id"]
		groupName = labels["aw_group_name"]
		groupTotal = labels["aw_group_total"]
	}
	task.statusMu.Unlock()

	ev.Name = rawName
	if dn := strings.TrimSpace(displayName); dn != "" {
		ev.DisplayName = dn
	} else if cleaned := stripDownloadHashSuffix(rawName); cleaned != "" {
		ev.DisplayName = cleaned
	}

	if gid := strings.TrimSpace(groupID); gid != "" {
		ev.GroupID = gid
	} else if awID := strings.TrimSpace(awTaskID); awID != "" {
		if m := mangaPageTaskIDPattern.FindStringSubmatch(awID); len(m) == 2 {
			ev.GroupID = m[1]
		}
	}

	if gname := strings.TrimSpace(groupName); gname != "" {
		ev.GroupName = gname
	}
	if rawTotal := strings.TrimSpace(groupTotal); rawTotal != "" {
		if total, convErr := strconv.Atoi(rawTotal); convErr == nil && total > 0 {
			ev.GroupTotal = total
		}
	}
}

func (e *Engine) emitEvent(mask TaskEventMask, task *Task, err error) {
	if task == nil {
		return
	}
	e.eventMu.RLock()
	if e.eventMask&mask == 0 || e.eventListener == nil {
		e.eventMu.RUnlock()
		return
	}
	listener := e.eventListener
	e.eventMu.RUnlock()

	// Select the complete wire literal; every progress event uses the same
	// static type, so no new concatenated string is necessary.
	var eventType string
	switch mask {
	case TaskEventDone:
		eventType = "task.done"
	case TaskEventError:
		eventType = "task.error"
	case TaskEventStart:
		eventType = "task.start"
	case TaskEventProgress:
		eventType = "task.progress"
	case TaskEventPause:
		eventType = "task.pause"
	case TaskEventDelete:
		eventType = "task.delete"
	default:
		return
	}

	ev := TaskEvent{
		Type:   eventType,
		TaskID: task.ID,
	}
	populateEventMetadata(&ev, task)
	if err != nil {
		ev.Error = err.Error()
	}
	// Encode into a fresh string builder rather than copying a marshaled
	// byte slice into a second payload. Encode appends one LF; keep the
	// exact Marshal wire by removing that suffix. Never reuse the builder.
	var payload strings.Builder
	if marshalErr := json.NewEncoder(&payload).Encode(ev); marshalErr != nil {
		return
	}
	func() {
		defer func() { _ = recover() }()
		listener(strings.TrimSuffix(payload.String(), "\n"))
	}()
}

func (e *Engine) Stop() {
	e.stopOnce.Do(func() {
		e.closeMu.Lock()
		e.closed = true
		e.closeMu.Unlock()

		for _, t := range e.filterTaskRefs(nil) {
			t.statusMu.Lock()
			wasRunning := t.Status == base.DownloadStatusRunning
			t.runGeneration++
			stopTick := t.stopTick
			tickDone := t.tickDone
			t.stopTick = nil
			t.tickDone = nil
			f := t.fetcher
			if wasRunning {
				t.Status = base.DownloadStatusPause
				if t.Progress != nil {
					t.Progress.Speed = 0
				}
			}
			t.statusMu.Unlock()

			if stopTick != nil {
				close(stopTick)
				if tickDone != nil {
					<-tickDone
				}
			}
			if f != nil && wasRunning {
				_ = f.Pause()
				e.persistFetcherSnapshot(t, f)
			}
			if f != nil {
				_ = f.Close()
			}
			e.persistTask(t)
		}

		e.wg.Wait()
		for _, fm := range e.managers {
			_ = fm.Close()
		}
		_ = e.tempFiles.Close()
		_ = e.storage.Close()
	})
}
