// Package webhook delivers events to customer endpoints.
//
// This file is demo content for the screenshots in the README.
package webhook

import (
	"bytes"
	"context"
	"fmt"
	"log/slog"
	"math/rand"
	"net/http"
	"time"
)

// Sender posts payloads and retries transient failures.
type Sender struct {
	Client      *http.Client
	MaxAttempts int
	BaseDelay   time.Duration
}

func (s *Sender) post(ctx context.Context, url string, body []byte) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	return s.Client.Do(req)
}

// Send delivers body to url, backing off exponentially between attempts.
func (s *Sender) Send(ctx context.Context, url string, body []byte) error {
	var lastErr error
	for attempt := 1; attempt <= s.MaxAttempts; attempt++ {
		resp, err := s.post(ctx, url, body)
		if err == nil && resp.StatusCode < 400 {
			return nil
		}
		if err == nil && resp.StatusCode != http.StatusTooManyRequests && resp.StatusCode < 500 {
			return fmt.Errorf("permanent failure: %s", resp.Status)
		}
		lastErr = err
		delay := s.BaseDelay<<attempt + time.Duration(rand.Int63n(int64(s.BaseDelay)))
		slog.Debug("retrying webhook", "attempt", attempt, "delay", delay)
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(delay):
		}
	}
	return fmt.Errorf("gave up after %d attempts: %w", s.MaxAttempts, lastErr)
}
