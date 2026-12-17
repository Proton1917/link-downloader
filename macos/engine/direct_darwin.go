package main

import (
	"context"
	"errors"

	"pandl/internal/queue"
)

func init() {
	methods["addDirect"] = method{run: func(s *server, _ context.Context, p params) (any, error) {
		return s.core.AddDirect(p.IDs, p.SaveDir), nil
	}}
	methods["getTask"] = method{inline: true, run: func(s *server, _ context.Context, p params) (any, error) {
		task, err := s.core.Queue.Get(p.ID)
		if errors.Is(err, queue.ErrNotFound) {
			return nil, nil
		}
		return task, err
	}}
}
