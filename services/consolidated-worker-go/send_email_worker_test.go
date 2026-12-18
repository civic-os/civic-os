package main

import (
	"context"
	"testing"

	"github.com/riverqueue/river"
)

func TestIsLastAttempt(t *testing.T) {
	cases := []struct {
		attempt, max int
		want         bool
	}{
		{1, 5, false},
		{4, 5, false},
		{5, 5, true},
		{6, 5, true},
		{1, 1, true},
	}
	for _, c := range cases {
		if got := isLastAttempt(c.attempt, c.max); got != c.want {
			t.Errorf("isLastAttempt(%d, %d) = %v, want %v", c.attempt, c.max, got, c.want)
		}
	}
}

// Only the record invitation template reports failures; any other template must
// return before touching the database (the nil pool would panic otherwise).
func TestReportInvitationFailureIgnoresOtherTemplates(t *testing.T) {
	w := &SendEmailWorker{}
	for _, name := range []string{"user_welcome", "payment_refund_failed", ""} {
		job := &river.Job[SendEmailArgs]{Args: SendEmailArgs{TemplateName: name}}
		w.reportInvitationFailure(context.Background(), job, "boom")
	}
}

// Without a pool (unit tests, misconfiguration) the report is skipped, not a panic.
func TestReportInvitationFailureWithoutPool(t *testing.T) {
	w := &SendEmailWorker{}
	job := &river.Job[SendEmailArgs]{Args: SendEmailArgs{TemplateName: recordInvitationTemplate}}
	w.reportInvitationFailure(context.Background(), job, "boom")
}
