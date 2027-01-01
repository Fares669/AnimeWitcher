// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package slim

import (
	"encoding/json"
	"errors"
	"sync"
	"sync/atomic"
	"time"

	"github.com/GopeedLab/gopeed/internal/fetcher"
	"github.com/GopeedLab/gopeed/pkg/base"
)

type RespCode int

const (
	CodeOk           RespCode = 0
	CodeError        RespCode = 1000
	CodeUnauthorized RespCode = 1001
	CodeInvalidParam RespCode = 1002
	CodeTaskNotFound RespCode = 2001
)

type Result[T any] struct {
	Code RespCode `json:"code"`
	Msg  string   `json:"msg"`
	Data T        `json:"data"`
}

func NewOkResult[T any](data T) *Result[T] {
	return &Result[T]{Code: CodeOk, Data: data}
}

func NewNilResult() *Result[any] {
	return &Result[any]{Code: CodeOk}
}

func NewErrorResult(msg string, code ...RespCode) *Result[any] {
	c := CodeError
	if len(code) > 0 {
		c = code[0]
	}
	return &Result[any]{Code: c, Msg: msg}
}

type StorageType string

const (
	StorageMem  StorageType = "mem"
	StorageBolt StorageType = "bolt"
)

type StartConfig struct {
	Network           string                      `json:"network"`
	Address           string                      `json:"address"`
	ApiEnable         *bool                       `json:"apiEnable,omitempty"`
	MCPEnable         bool                        `json:"mcpEnable"`
	RefreshInterval   int                         `json:"refreshInterval"`
	Storage           StorageType                 `json:"storage"`
	StorageDir        string                      `json:"storageDir"`
	TempDir           string                      `json:"tempDir"`
	WhiteDownloadDirs []string                    `json:"whiteDownloadDirs"`
	ApiToken          string                      `json:"apiToken"`
	DownloadConfig    *base.DownloaderStoreConfig `json:"downloadConfig"`
	ProductionMode    bool                        `json:"-"`
	NativeMode        bool                        `json:"-"`
}

func (c *StartConfig) Init() *StartConfig {
	if c.RefreshInterval <= 0 {
		c.RefreshInterval = 350
	}
	if c.Storage == "" {
		c.Storage = StorageBolt
	}
	if c.StorageDir == "" {
		c.StorageDir = "./"
	}
	return c
}

type APIServerState struct {
	Enabled      bool   `json:"enabled"`
	MCPEnabled   bool   `json:"mcpEnabled"`
	Running      bool   `json:"running"`
	Network      string `json:"network"`
	Address      string `json:"address"`
	RunningPort  int    `json:"runningPort"`
	PendingApply bool   `json:"pendingApply"`
	LastError    string `json:"lastError"`
}

type APIServerOperationResult struct {
	State *APIServerState `json:"state"`
	Error string          `json:"error"`
}

type CreateTask struct {
	Rid  string        `json:"rid"`
	Req  *base.Request `json:"req"`
	Opts *base.Options `json:"opts"`
}

type PatchTask struct {
	Req  *base.Request `json:"req"`
	Opts *base.Options `json:"opts"`
}

type CreateTaskBatchResult struct {
	TaskIDs  []string `json:"taskIds"`
	ParentID string   `json:"parentId,omitempty"`
}

type TaskFilter struct {
	IDs         []string
	Statuses    []base.Status
	NotStatuses []base.Status
}

type TaskError struct {
	Code   string `json:"code"`
	Detail string `json:"detail"`
}

func newTaskError(err error) *TaskError {
	if err == nil {
		return nil
	}
	wrapped := fetcher.WithCommonErrorCode(err)
	code := fetcher.ErrorCodeUnknown
	var coded fetcher.CodedError
	if errors.As(wrapped, &coded) {
		code = coded.TaskErrorCode()
	}
	return &TaskError{
		Code:   code,
		Detail: err.Error(),
	}
}

type Progress struct {
	Used        int64 `json:"used"`
	Speed       int64 `json:"speed"`
	Downloaded  int64 `json:"downloaded"`
	UploadSpeed int64 `json:"uploadSpeed"`
	Uploaded    int64 `json:"uploaded"`
}

type FileRuntimeStatus struct {
	Index      int   `json:"index"`
	Size       int64 `json:"size"`
	Downloaded int64 `json:"downloaded"`
}

type TaskRuntimeStatus struct {
	Status          base.Status         `json:"status"`
	Used            int64               `json:"used"`
	Speed           int64               `json:"speed"`
	Downloaded      int64               `json:"downloaded"`
	Total           int64               `json:"total"`
	UploadSpeed     int64               `json:"uploadSpeed"`
	Uploaded        int64               `json:"uploaded"`
	ExtractStatus   string              `json:"extractStatus"`
	ExtractProgress int                 `json:"extractProgress"`
	Files           []FileRuntimeStatus `json:"files"`
}

type speedSample struct {
	at    time.Time
	bytes int64
}

type Task struct {
	ID        string               `json:"id"`
	Protocol  string               `json:"protocol"`
	Meta      *fetcher.FetcherMeta `json:"meta"`
	ParentID  string               `json:"parentId,omitempty"`
	Status    base.Status          `json:"status"`
	Error     *TaskError           `json:"error,omitempty"`
	Uploading bool                 `json:"uploading"`
	Progress  *Progress            `json:"progress"`
	CreatedAt time.Time            `json:"createdAt"`
	UpdatedAt time.Time            `json:"updatedAt"`
	DoneAt    *time.Time           `json:"doneAt"`

	// Runtime state (not serialized).
	mu              sync.Mutex
	statusMu        sync.Mutex
	deleted         atomic.Bool
	runGeneration   uint64
	manager         fetcher.FetcherManager
	fetcher         fetcher.Fetcher
	watchedFetcher  fetcher.Fetcher
	stopTick        chan struct{}
	tickDone        chan struct{}
	speedSamples    speedSampleWindow
	lastSampleTime  time.Time
	lastSampleBytes int64
}

func (t *Task) Name() string {
	if t.Meta == nil {
		return ""
	}
	if t.Meta.Opts != nil && t.Meta.Opts.Name != "" {
		return t.Meta.Opts.Name
	}
	if t.Meta.Res != nil && len(t.Meta.Res.Files) > 0 && t.Meta.Res.Files[0] != nil && t.Meta.Res.Files[0].Name != "" {
		return t.Meta.Res.Files[0].Name
	}
	if t.Meta.Res != nil && t.Meta.Res.Name != "" {
		return t.Meta.Res.Name
	}
	if t.manager != nil && t.Meta.Req != nil {
		return t.manager.ParseName(t.Meta.Req.URL)
	}
	return ""
}

func (t *Task) cloneSnapshot() *Task {
	t.statusMu.Lock()
	defer t.statusMu.Unlock()
	cp := &Task{
		ID:        t.ID,
		Protocol:  t.Protocol,
		Status:    t.Status,
		Uploading: t.Uploading,
		CreatedAt: t.CreatedAt,
		UpdatedAt: t.UpdatedAt,
	}
	if t.Error != nil {
		errCopy := *t.Error
		cp.Error = &errCopy
	}
	if t.Progress != nil {
		p := *t.Progress
		cp.Progress = &p
	}
	if t.DoneAt != nil {
		d := *t.DoneAt
		cp.DoneAt = &d
	}
	if t.Meta != nil {
		raw, err := json.Marshal(t.Meta)
		if err == nil {
			var metaCopy fetcher.FetcherMeta
			if json.Unmarshal(raw, &metaCopy) == nil {
				cp.Meta = &metaCopy
			}
		}
	}
	return cp
}

type TaskEventMask uint64

const (
	TaskEventDone TaskEventMask = 1 << iota
	TaskEventError
	TaskEventStart
	TaskEventProgress
	TaskEventPause
	TaskEventDelete
)

const AllTaskEventMask = TaskEventDone |
	TaskEventError |
	TaskEventStart |
	TaskEventProgress |
	TaskEventPause |
	TaskEventDelete

type TaskEvent struct {
	Type        string `json:"type"`
	TaskID      string `json:"taskId"`
	Name        string `json:"name,omitempty"`
	DisplayName string `json:"displayName,omitempty"`
	GroupID     string `json:"groupId,omitempty"`
	GroupName   string `json:"groupName,omitempty"`
	GroupTotal  int    `json:"groupTotal,omitempty"`
	Error       string `json:"error,omitempty"`
}

type TaskEventListener func(payload string)

var (
	ErrTaskNotFound        = errors.New("task not found")
	ErrUnsupportedProtocol = errors.New("unsupported protocol")
)
