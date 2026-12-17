package queue

import (
	"time"

	"pandl/internal/engine"
)

var engineStarted = time.Now().UnixNano()

// 上次运行的写入可能晚于最近一次 checkpoint。只信任原有分段记录，后续写入由引擎覆盖。
func interruptedWrite(t *Task, src *engine.Source, before, now OutputFile) bool {
	return t.Crashes == 1 && t.Writing && t.Tracking && t.State.Started &&
		src.Fetch == nil && !src.NoRange && len(t.Outputs) == 1 && before.Relative == "" &&
		now.ID == before.ID && now.Size == before.Size && now.Size == src.Size &&
		now.Size > 0 && t.State.Size == now.Size &&
		now.Modified > before.Modified && now.Modified <= engineStarted
}
