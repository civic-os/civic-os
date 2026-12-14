package main

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/jackc/pgx/v5/pgxpool"
)

// Payment events (v0.93.0): triggers on payments.transactions and payments.refunds call the handler an
// entity names in metadata.entities.payment_event_rpc, inside the worker's own transaction. These tests
// check that the worker's writes deliver one event each, and that a handler error never blocks or
// retries them: dispatch records it in payments.entity_event_failures and the status commits.

// eventEntity is a throwaway entity with a registered handler that records every event it receives.
type eventEntity struct {
	Type    string // metadata.entities.table_name, also used as transactions.entity_type
	Handler string
	log     string
}

// newEventEntity creates public.<entity>_log, a handler public.<entity>_h(jsonb) that inserts each event
// there (and then raises when raising is set, so its insert rolls back), and registers it on a
// metadata.entities row. The pool connects as the deployment role with no JWT, which may set
// payment_event_rpc. Everything is dropped when the test ends.
func newEventEntity(t *testing.T, pool *pgxpool.Pool, raising bool) eventEntity {
	t.Helper()
	ctx := context.Background()
	name := "pee_go_" + randomSuffix()
	e := eventEntity{Type: name, Handler: name + "_h", log: name + "_log"}
	body := `INSERT INTO public.` + e.log + ` (event) VALUES (p_event);`
	if raising {
		body += ` RAISE EXCEPTION 'handler refused %', p_event->>'event';`
	}
	stmts := []string{
		`CREATE TABLE public.` + e.log + ` (n serial PRIMARY KEY, event jsonb NOT NULL)`,
		`CREATE FUNCTION public.` + e.Handler + `(p_event jsonb) RETURNS void LANGUAGE plpgsql AS $$ BEGIN ` + body + ` END $$`,
		`INSERT INTO metadata.entities (table_name, display_name, payment_event_rpc) VALUES ('` + name + `', 'Payment event test', '` + e.Handler + `')`,
	}
	t.Cleanup(func() {
		for _, s := range []string{
			`DELETE FROM metadata.entities WHERE table_name = '` + name + `'`,
			`DROP FUNCTION IF EXISTS public.` + e.Handler + `(jsonb)`,
			`DROP TABLE IF EXISTS public.` + e.log,
		} {
			if _, err := pool.Exec(context.Background(), s); err != nil {
				t.Errorf("cleanup event entity %s: %v", name, err)
			}
		}
	})
	for _, s := range stmts {
		if _, err := pool.Exec(ctx, s); err != nil {
			t.Fatalf("create event entity: %v", err)
		}
	}
	return e
}

type recordedEvent struct {
	Event    string
	RefundID *string
}

func (e eventEntity) events(t *testing.T, pool *pgxpool.Pool) []recordedEvent {
	t.Helper()
	rows, err := pool.Query(context.Background(),
		`SELECT event->>'event', event->>'refund_id' FROM public.`+e.log+` ORDER BY n`)
	if err != nil {
		t.Fatalf("read events: %v", err)
	}
	defer rows.Close()
	var out []recordedEvent
	for rows.Next() {
		var r recordedEvent
		if err := rows.Scan(&r.Event, &r.RefundID); err != nil {
			t.Fatal(err)
		}
		out = append(out, r)
	}
	return out
}

type failureRow struct {
	Event   string
	Handler string
	Error   string
}

func eventFailures(t *testing.T, pool *pgxpool.Pool, txID string) []failureRow {
	t.Helper()
	rows, err := pool.Query(context.Background(),
		`SELECT event, handler, error_message FROM payments.entity_event_failures
		  WHERE transaction_id = $1::uuid ORDER BY id`, txID)
	if err != nil {
		t.Fatalf("read failures: %v", err)
	}
	defer rows.Close()
	var out []failureRow
	for rows.Next() {
		var f failureRow
		if err := rows.Scan(&f.Event, &f.Handler, &f.Error); err != nil {
			t.Fatal(err)
		}
		out = append(out, f)
	}
	return out
}

func countTemplateNotifications(t *testing.T, pool *pgxpool.Pool, userID, template string) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(context.Background(),
		`SELECT count(*) FROM metadata.notifications WHERE user_id = $1::uuid AND template_name = $2`,
		userID, template).Scan(&n); err != nil {
		t.Fatalf("count notifications: %v", err)
	}
	return n
}

func TestPaymentEvents_RefundWorkerSuccessDeliversOneEvent(t *testing.T) {
	pool := testPool(t)
	e := newEventEntity(t, pool, false)
	user := newTestUser(t, pool)
	piID := "pi_test_" + randomSuffix()
	txID := insertTransaction(t, pool, user, txFixture{Status: "succeeded", ProviderPaymentID: piID,
		EntityType: e.Type, EntityID: "1"})
	refundID := insertRefund(t, pool, txID, user, refundFixture{})

	prov := &fakeProvider{refundResult: &RefundResult{RefundID: "re_test_" + randomSuffix(), Status: "succeeded"}}
	if err := runRefund(NewRefundWorker(pool, prov, metadataSettings{}),
		RefundWorkerArgs{RefundID: refundID, PaymentIntentID: piID, AmountCents: 500}); err != nil {
		t.Fatalf("Work: %v", err)
	}

	got := e.events(t, pool)
	if len(got) != 1 || got[0].Event != "refund_succeeded" || got[0].RefundID == nil || *got[0].RefundID != refundID {
		t.Errorf("events = %+v, want one refund_succeeded for %s", got, refundID)
	}
	if f := eventFailures(t, pool, txID); len(f) != 0 {
		t.Errorf("failures = %+v, want none", f)
	}
}

func TestPaymentEvents_RefundWorkerFailureDeliversEventAndNotifiesInitiator(t *testing.T) {
	pool := testPool(t)
	e := newEventEntity(t, pool, false)
	payer := newTestUser(t, pool)
	staff := newTestUser(t, pool)
	piID := "pi_test_" + randomSuffix()
	txID := insertTransaction(t, pool, payer, txFixture{Status: "succeeded", ProviderPaymentID: piID,
		EntityType: e.Type, EntityID: "2"})
	refundID := insertRefund(t, pool, txID, staff, refundFixture{})

	prov := &fakeProvider{refundErr: errors.New("charge disputed " + randomSuffix())}
	if err := runRefund(NewRefundWorker(pool, prov, metadataSettings{}),
		RefundWorkerArgs{RefundID: refundID, PaymentIntentID: piID, AmountCents: 500}); err != nil {
		t.Fatalf("Work returned %v, want nil (no retry)", err)
	}

	if row := loadRefund(t, refundID); row.Status != "failed" {
		t.Fatalf("refund status = %q, want failed", row.Status)
	}
	got := e.events(t, pool)
	if len(got) != 1 || got[0].Event != "refund_failed" {
		t.Errorf("events = %+v, want one refund_failed", got)
	}
	if n := countTemplateNotifications(t, pool, staff, "payment_refund_failed"); n != 1 {
		t.Errorf("initiator payment_refund_failed notifications = %d, want 1", n)
	}
	if n := countTemplateNotifications(t, pool, payer, "payment_refund_failed"); n != 0 {
		t.Errorf("payer payment_refund_failed notifications = %d, want 0", n)
	}
}

func TestPaymentEvents_RaisingHandlerDoesNotBlockRefund(t *testing.T) {
	pool := testPool(t)
	e := newEventEntity(t, pool, true)
	user := newTestUser(t, pool)
	piID := "pi_test_" + randomSuffix()
	txID := insertTransaction(t, pool, user, txFixture{Status: "succeeded", ProviderPaymentID: piID,
		EntityType: e.Type, EntityID: "3"})
	refundID := insertRefund(t, pool, txID, user, refundFixture{})

	prov := &fakeProvider{refundResult: &RefundResult{RefundID: "re_test_" + randomSuffix(), Status: "succeeded"}}
	if err := runRefund(NewRefundWorker(pool, prov, metadataSettings{}),
		RefundWorkerArgs{RefundID: refundID, PaymentIntentID: piID, AmountCents: 500}); err != nil {
		t.Fatalf("Work returned %v, want nil: a handler error must not make River retry", err)
	}

	if row := loadRefund(t, refundID); row.Status != "succeeded" {
		t.Errorf("refund status = %q, want succeeded", row.Status)
	}
	if got := e.events(t, pool); len(got) != 0 {
		t.Errorf("events = %+v, want none: the raising handler's insert rolls back", got)
	}
	f := eventFailures(t, pool, txID)
	if len(f) != 1 || f[0].Event != "refund_succeeded" || f[0].Handler != e.Handler || f[0].Error != "handler refused refund_succeeded" {
		t.Errorf("failures = %+v, want one refund_succeeded failure from %s", f, e.Handler)
	}
}

func TestPaymentEvents_WebhookWithRaisingHandlerReturns200(t *testing.T) {
	pool := testPool(t)
	e := newEventEntity(t, pool, true)
	s := NewWebhookHTTPServer(NewWebhookHandler(pool), testWebhookSecret, "0")
	user := newTestUser(t, pool)
	piID := "pi_test_" + randomSuffix()
	txID := insertTransaction(t, pool, user, txFixture{Status: "pending", ProviderPaymentID: piID,
		EntityType: e.Type, EntityID: "4"})

	deliver := func(eventType, objectJSON string) {
		t.Helper()
		eventID := "evt_test_" + randomSuffix()
		cleanupWebhook(t, pool, eventID)
		rec := httptest.NewRecorder()
		s.HandleStripeWebhook(rec, signedRequest(t, http.MethodPost, eventPayload(eventID, eventType, objectJSON), testWebhookSecret))
		if rec.Code != http.StatusOK {
			t.Fatalf("%s: status = %d, want 200 (body %q)", eventType, rec.Code, rec.Body.String())
		}
		if row := webhookRows(t, pool, eventID); !row.Processed || row.ErrorMessage != nil {
			t.Errorf("%s: webhook row = %+v, want processed without error", eventType, row)
		}
	}

	deliver("payment_intent.succeeded", paymentIntentJSON(piID))
	if got := txStatus(t, pool, txID); got != "succeeded" {
		t.Errorf("transaction status = %q, want succeeded", got)
	}

	refundID := insertRefund(t, pool, txID, user, refundFixture{Status: "pending"})
	deliver("charge.refunded", chargeJSON("ch_test_"+randomSuffix(), piID))
	if st, _ := refundStatus(t, pool, refundID); st != "succeeded" {
		t.Errorf("refund status = %q, want succeeded", st)
	}

	f := eventFailures(t, pool, txID)
	if len(f) != 2 || f[0].Event != "payment_succeeded" || f[1].Event != "refund_succeeded" {
		t.Errorf("failures = %+v, want payment_succeeded then refund_succeeded", f)
	}
}
