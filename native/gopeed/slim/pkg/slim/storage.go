// Copyright 2024 The Gopeed Authors. Adapted for AnimeWitcher slim HTTP+HLS build (GNU GPLv3).
package slim

import (
	"encoding/json"
	"os"
	"path/filepath"
	"reflect"
	"sync"

	"go.etcd.io/bbolt"
)

const dbFile = "gopeed.db"

// Storage persists task metadata, protocol checkpoints, and engine config.
type Storage interface {
	Setup(buckets []string) error
	Put(bucket, key string, v any) error
	Get(bucket, key string, v any) (bool, error)
	List(bucket string, v any) error
	Delete(bucket, key string) error
	Close() error
}

// MemStorage is an in-memory Storage implementation used for tests.
type MemStorage struct {
	mu   sync.RWMutex
	data map[string]map[string][]byte
}

func NewMemStorage() *MemStorage {
	return &MemStorage{
		data: make(map[string]map[string][]byte),
	}
}

func (m *MemStorage) Setup(buckets []string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, b := range buckets {
		if _, ok := m.data[b]; !ok {
			m.data[b] = make(map[string][]byte)
		}
	}
	return nil
}

func (m *MemStorage) Put(bucket, key string, v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.data[bucket] == nil {
		m.data[bucket] = make(map[string][]byte)
	}
	m.data[bucket][key] = raw
	return nil
}

func (m *MemStorage) Get(bucket, key string, v any) (bool, error) {
	m.mu.RLock()
	raw, ok := m.data[bucket][key]
	m.mu.RUnlock()
	if !ok {
		return false, nil
	}
	if err := json.Unmarshal(raw, v); err != nil {
		return false, err
	}
	return true, nil
}

func (m *MemStorage) List(bucket string, v any) error {
	m.mu.RLock()
	entries := make([][]byte, 0, len(m.data[bucket]))
	for _, raw := range m.data[bucket] {
		entries = append(entries, raw)
	}
	m.mu.RUnlock()
	return unmarshalSlice(entries, v)
}

func (m *MemStorage) Delete(bucket, key string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	delete(m.data[bucket], key)
	return nil
}

func (m *MemStorage) Close() error {
	return nil
}

// BoltStorage persists engine state in gopeed.db (mode 0600).
type BoltStorage struct {
	db   *bbolt.DB
	path string
}

func NewBoltStorage(dir string) (*BoltStorage, error) {
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return nil, err
	}
	path := filepath.Join(dir, dbFile)
	db, err := bbolt.Open(path, 0o600, nil)
	if err != nil {
		return nil, err
	}
	return &BoltStorage{db: db, path: path}, nil
}

func (b *BoltStorage) Setup(buckets []string) error {
	return b.db.Update(func(tx *bbolt.Tx) error {
		for _, bucket := range buckets {
			if _, err := tx.CreateBucketIfNotExists([]byte(bucket)); err != nil {
				return err
			}
		}
		return nil
	})
}

func (b *BoltStorage) Put(bucket, key string, v any) error {
	raw, err := json.Marshal(v)
	if err != nil {
		return err
	}
	return b.db.Update(func(tx *bbolt.Tx) error {
		bk := tx.Bucket([]byte(bucket))
		if bk == nil {
			var createErr error
			bk, createErr = tx.CreateBucketIfNotExists([]byte(bucket))
			if createErr != nil {
				return createErr
			}
		}
		return bk.Put([]byte(key), raw)
	})
}

func (b *BoltStorage) Get(bucket, key string, v any) (bool, error) {
	var found bool
	var raw []byte
	err := b.db.View(func(tx *bbolt.Tx) error {
		bk := tx.Bucket([]byte(bucket))
		if bk == nil {
			return nil
		}
		data := bk.Get([]byte(key))
		if data == nil {
			return nil
		}
		found = true
		raw = append([]byte(nil), data...)
		return nil
	})
	if err != nil || !found {
		return false, err
	}
	if err := json.Unmarshal(raw, v); err != nil {
		return false, err
	}
	return true, nil
}

func (b *BoltStorage) List(bucket string, v any) error {
	var entries [][]byte
	err := b.db.View(func(tx *bbolt.Tx) error {
		bk := tx.Bucket([]byte(bucket))
		if bk == nil {
			return nil
		}
		return bk.ForEach(func(_, data []byte) error {
			cp := append([]byte(nil), data...)
			entries = append(entries, cp)
			return nil
		})
	})
	if err != nil {
		return err
	}
	return unmarshalSlice(entries, v)
}

func (b *BoltStorage) Delete(bucket, key string) error {
	return b.db.Update(func(tx *bbolt.Tx) error {
		bk := tx.Bucket([]byte(bucket))
		if bk == nil {
			return nil
		}
		return bk.Delete([]byte(key))
	})
}

func (b *BoltStorage) Close() error {
	if b.db == nil {
		return nil
	}
	return b.db.Close()
}

func unmarshalSlice(entries [][]byte, dst any) error {
	rv := reflect.ValueOf(dst)
	sliceVal := rv.Elem()
	elemType := sliceVal.Type().Elem()
	isPtr := elemType.Kind() == reflect.Ptr
	baseType := elemType
	if isPtr {
		baseType = elemType.Elem()
	}
	out := reflect.MakeSlice(sliceVal.Type(), 0, len(entries))
	for _, raw := range entries {
		itemPtr := reflect.New(baseType)
		if err := json.Unmarshal(raw, itemPtr.Interface()); err != nil {
			return err
		}
		if isPtr {
			out = reflect.Append(out, itemPtr)
		} else {
			out = reflect.Append(out, itemPtr.Elem())
		}
	}
	sliceVal.Set(out)
	return nil
}
