// Reuse the native rolling speed history's backing storage.
package slim

import "slices"

// speedSampleWindow is private to the task's statusMu. len(values) is the
// number of live samples and cap(values) is the ring's backing capacity.
// Their logical arrival order starts at head, not necessarily values[0].
// Reset with the task's other per-generation speed sampling state.
type speedSampleWindow struct {
	values []speedSample
	head   int
}

func (w *speedSampleWindow) len() int { return len(w.values) }

func (w *speedSampleWindow) first() speedSample {
	return w.values[:cap(w.values)][w.head]
}

// copyLive copies the logical arrival order into a separate contiguous slice.
func (w *speedSampleWindow) copyLive(dst []speedSample) {
	count := len(w.values)
	if count == 0 {
		return
	}
	buffer := w.values[:cap(w.values)]
	span := min(count, len(buffer)-w.head)
	copy(dst, buffer[w.head:w.head+span])
	copy(dst[span:], buffer[:count-span])
}

func (w *speedSampleWindow) push(sample speedSample) {
	count, capacity := len(w.values), cap(w.values)
	if w.head == 0 {
		// Match ordinary append while the queue is contiguous, including
		// the first samples of short downloads.
		w.values = append(w.values, sample)
		return
	}
	if count == capacity {
		// Grow with the standard slice allocator and preserve arrival order.
		// A full slice needs a new backing array, so copying from the old
		// ring into it cannot overlap even when wrapped.
		next := slices.Grow(w.values, 1)[:count+1]
		w.copyLive(next[:count])
		next[count] = sample
		w.values = next
		w.head = 0
		return
	}

	buffer := w.values[:capacity]
	// Wrap without adding two potentially large indices before the check.
	remaining := capacity - w.head
	tail := count - remaining
	if count < remaining {
		tail = w.head + count
	}
	buffer[tail] = sample
	w.values = buffer[:count+1]
}

func (w *speedSampleWindow) popFirst() {
	count := len(w.values)
	buffer := w.values[:cap(w.values)]
	// Drop the expired time.Time's references; the array is being reused.
	buffer[w.head] = speedSample{}
	w.head++
	if w.head == len(buffer) || count == 1 {
		w.head = 0
	}
	w.values = buffer[:count-1]
}

func (w *speedSampleWindow) shrinkIfSparse() {
	count, capacity := len(w.values), cap(w.values)
	// The normal 350ms window stays warm. A long unusual burst or backward
	// clock jump can retain many more samples; release most of that backing
	// storage once the live history shrinks, with hysteresis to avoid churn.
	if capacity <= 64 || count > capacity/4 {
		return
	}
	if count == 0 {
		*w = speedSampleWindow{}
		return
	}
	// count <= capacity/4, so doubling it cannot overflow.
	next := make([]speedSample, count, max(16, 2*count))
	w.copyLive(next)
	w.values = next
	w.head = 0
}
