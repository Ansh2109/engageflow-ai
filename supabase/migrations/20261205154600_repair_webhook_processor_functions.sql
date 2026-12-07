-- Restores processor RPCs on databases where the webhook columns exist but the
-- original migration functions were never applied. Additive and idempotent.
BEGIN;

ALTER TABLE public.webhook_events
    ADD COLUMN IF NOT EXISTS processing_outcome TEXT,
    ADD COLUMN IF NOT EXISTS matched_automation_ids UUID[],
    ADD COLUMN IF NOT EXISTS claim_token UUID,
    ADD COLUMN IF NOT EXISTS claim_expires_at TIMESTAMPTZ,
    ADD COLUMN IF NOT EXISTS next_attempt_at TIMESTAMPTZ;

CREATE INDEX IF NOT EXISTS webhook_events_claimable_due_idx
    ON public.webhook_events (processing_status, next_attempt_at, received_at, id)
    WHERE processing_status IN ('PENDING', 'PROCESSING');

CREATE OR REPLACE FUNCTION public.claim_instagram_webhook_events(
    p_batch_size INTEGER,
    p_lease_seconds INTEGER
)
RETURNS TABLE (
    event_id UUID,
    external_event_id TEXT,
    event_type TEXT,
    event_payload JSONB,
    attempts INTEGER,
    claim_token UUID
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET row_security = off
AS $$
DECLARE
    v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
BEGIN
    IF NOT (
        COALESCE(auth.role() = 'service_role', FALSE)
        OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'SERVICE_ROLE_REQUIRED';
    END IF;
    IF p_batch_size IS NULL OR p_batch_size NOT BETWEEN 1 AND 5
       OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 180 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_CLAIM_LIMITS';
    END IF;

    UPDATE public.webhook_events
       SET processing_status = 'FAILED', processing_outcome = 'TERMINAL_FAILURE',
           error_message = 'MAX_ATTEMPTS_EXCEEDED', processed_at = v_now,
           claim_token = NULL, claim_expires_at = NULL, next_attempt_at = NULL
     WHERE attempts >= 5
       AND (processing_status = 'PENDING'
            OR (processing_status = 'PROCESSING' AND claim_expires_at <= v_now));

    RETURN QUERY
    WITH candidates AS (
        SELECT id FROM public.webhook_events
        WHERE attempts < 5
          AND (next_attempt_at IS NULL OR next_attempt_at <= v_now)
          AND (processing_status = 'PENDING'
               OR (processing_status = 'PROCESSING' AND claim_expires_at <= v_now))
        ORDER BY received_at, id
        FOR UPDATE SKIP LOCKED
        LIMIT p_batch_size
    ), claimed AS (
        UPDATE public.webhook_events AS event
           SET processing_status = 'PROCESSING', attempts = event.attempts + 1,
               claim_token = extensions.gen_random_uuid(),
               claim_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
               next_attempt_at = NULL
          FROM candidates
         WHERE event.id = candidates.id
        RETURNING event.*
    )
    SELECT id, external_event_id, event_type, event_payload, attempts, claim_token
    FROM claimed;
END;
$$;

CREATE OR REPLACE FUNCTION public.finish_instagram_webhook_event(
    p_event_id UUID,
    p_claim_token UUID,
    p_outcome TEXT,
    p_instagram_account_id UUID,
    p_matched_automation_ids UUID[],
    p_error_code TEXT
)
RETURNS TABLE (processing_status TEXT, processing_outcome TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET row_security = off
AS $$
DECLARE
    v_event public.webhook_events%ROWTYPE;
    v_status TEXT;
    v_outcome TEXT;
    v_next_attempt_at TIMESTAMPTZ;
    v_business_id TEXT;
BEGIN
    IF NOT (
        COALESCE(auth.role() = 'service_role', FALSE)
        OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'SERVICE_ROLE_REQUIRED';
    END IF;
    IF p_outcome NOT IN ('MATCHED', 'NO_MATCH', 'IGNORED', 'RETRYABLE_FAILURE', 'TERMINAL_FAILURE')
       OR p_matched_automation_ids IS NULL
       OR (p_outcome = 'MATCHED' AND pg_catalog.cardinality(p_matched_automation_ids) = 0)
       OR (p_outcome <> 'MATCHED' AND pg_catalog.cardinality(p_matched_automation_ids) <> 0) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_EVENT_OUTCOME';
    END IF;

    SELECT * INTO v_event
    FROM public.webhook_events
    WHERE id = p_event_id AND processing_status = 'PROCESSING'
      AND claim_token = p_claim_token AND claim_expires_at > pg_catalog.clock_timestamp()
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'WEBHOOK_CLAIM_LOST';
    END IF;

    v_business_id := v_event.event_payload #>> '{entry,id}';
    IF p_outcome IN ('MATCHED', 'NO_MATCH') AND NOT EXISTS (
        SELECT 1 FROM public.instagram_accounts
        WHERE id = p_instagram_account_id
          AND instagram_business_id = v_business_id
          AND connection_status = 'CONNECTED'
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_EVENT_ACCOUNT_MAPPING';
    END IF;

    IF p_outcome = 'MATCHED' AND EXISTS (
        SELECT 1
        FROM pg_catalog.unnest(p_matched_automation_ids) AS matched(id)
        LEFT JOIN public.automations AS automation
          ON automation.id = matched.id
         AND automation.instagram_account_id = p_instagram_account_id
         AND automation.status = 'ACTIVE'
        WHERE automation.id IS NULL
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_MATCHED_AUTOMATION';
    END IF;

    IF p_outcome = 'RETRYABLE_FAILURE' AND v_event.attempts < 5 THEN
        v_status := 'PENDING';
        v_outcome := 'RETRYABLE_FAILURE';
        v_next_attempt_at := pg_catalog.clock_timestamp()
            + pg_catalog.make_interval(secs => LEAST(30 * pg_catalog.power(2, GREATEST(v_event.attempts - 1, 0)), 900)::INTEGER);
    ELSIF p_outcome IN ('RETRYABLE_FAILURE', 'TERMINAL_FAILURE') THEN
        v_status := 'FAILED';
        v_outcome := 'TERMINAL_FAILURE';
    ELSIF p_outcome = 'IGNORED' THEN
        v_status := 'IGNORED';
        v_outcome := 'IGNORED';
    ELSE
        v_status := 'COMPLETED';
        v_outcome := p_outcome;
    END IF;

    RETURN QUERY
    UPDATE public.webhook_events
       SET instagram_account_id = p_instagram_account_id,
           processing_status = v_status,
           processing_outcome = v_outcome,
           matched_automation_ids = p_matched_automation_ids,
           error_message = CASE WHEN v_status IN ('COMPLETED', 'IGNORED') THEN NULL ELSE COALESCE(p_error_code, 'PROCESSING_FAILED') END,
           processed_at = CASE WHEN v_status = 'PENDING' THEN NULL ELSE pg_catalog.clock_timestamp() END,
           claim_token = NULL, claim_expires_at = NULL, next_attempt_at = v_next_attempt_at
     WHERE id = p_event_id
     RETURNING webhook_events.processing_status, webhook_events.processing_outcome;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_instagram_webhook_events(INTEGER, INTEGER)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.claim_instagram_webhook_events(INTEGER, INTEGER) TO service_role;
REVOKE ALL ON FUNCTION public.finish_instagram_webhook_event(UUID, UUID, TEXT, UUID, UUID[], TEXT)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finish_instagram_webhook_event(UUID, UUID, TEXT, UUID, UUID[], TEXT) TO service_role;

COMMIT;
