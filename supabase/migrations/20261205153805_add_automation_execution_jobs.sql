-- Durable, service-role-only execution outbox for comment-triggered actions.
-- This migration is additive and intentionally does not enable live Meta sends.
BEGIN;

CREATE TABLE public.automation_execution_jobs (
    id UUID PRIMARY KEY DEFAULT extensions.gen_random_uuid(),
    webhook_event_id UUID NOT NULL REFERENCES public.webhook_events(id) ON DELETE CASCADE,
    automation_id UUID NOT NULL REFERENCES public.automations(id) ON DELETE CASCADE,
    owner_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    instagram_account_id UUID NOT NULL REFERENCES public.instagram_accounts(id) ON DELETE CASCADE,
    action_type TEXT NOT NULL CHECK (action_type IN ('PRIVATE_REPLY', 'PUBLIC_REPLY')),
    comment_id TEXT NOT NULL CHECK (comment_id ~ '^[0-9]{1,64}$'),
    recipient_id TEXT,
    message_text TEXT NOT NULL CHECK (char_length(message_text) BETWEEN 1 AND 2200),
    status TEXT NOT NULL DEFAULT 'PENDING'
        CHECK (status IN ('PENDING', 'PROCESSING', 'COMPLETED', 'FAILED', 'SKIPPED')),
    attempts INTEGER NOT NULL DEFAULT 0 CHECK (attempts >= 0 AND attempts <= 5),
    claim_token UUID,
    claim_expires_at TIMESTAMPTZ,
    next_attempt_at TIMESTAMPTZ,
    provider_response JSONB,
    error_code TEXT,
    error_message TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT pg_catalog.now(),
    completed_at TIMESTAMPTZ,
    CONSTRAINT automation_execution_jobs_once
        UNIQUE (webhook_event_id, automation_id, action_type),
    CONSTRAINT automation_execution_jobs_owner_account
        FOREIGN KEY (instagram_account_id, owner_id)
        REFERENCES public.instagram_accounts(id, owner_id) ON DELETE CASCADE,
    CONSTRAINT automation_execution_jobs_owner_automation
        FOREIGN KEY (automation_id, owner_id)
        REFERENCES public.automations(id, owner_id) ON DELETE CASCADE
);

CREATE INDEX automation_execution_jobs_claimable_idx
    ON public.automation_execution_jobs (status, next_attempt_at, created_at, id)
    WHERE status IN ('PENDING', 'PROCESSING');

ALTER TABLE public.automation_execution_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.automation_execution_jobs
    FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.materialize_automation_execution_jobs()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET row_security = off
AS $$
DECLARE
    v_inserted INTEGER;
    v_public_inserted INTEGER;
BEGIN
    IF NOT (
        COALESCE(auth.role() = 'service_role', FALSE)
        OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'SERVICE_ROLE_REQUIRED';
    END IF;

    INSERT INTO public.automation_execution_jobs (
        webhook_event_id, automation_id, owner_id, instagram_account_id,
        action_type, comment_id, recipient_id, message_text
    )
    SELECT
        event.id,
        automation.id,
        automation.owner_id,
        automation.instagram_account_id,
        'PRIVATE_REPLY',
        event.event_payload #>> '{entry,change,value,id}',
        event.event_payload #>> '{entry,change,value,from,id}',
        action.message_text
    FROM public.webhook_events AS event
    CROSS JOIN LATERAL pg_catalog.unnest(event.matched_automation_ids) AS matched(automation_id)
    JOIN public.automations AS automation
      ON automation.id = matched.automation_id
     AND automation.instagram_account_id = event.instagram_account_id
    JOIN public.automation_actions AS action ON action.automation_id = automation.id
    WHERE event.processing_status = 'COMPLETED'
      AND event.processing_outcome = 'MATCHED'
      AND automation.status = 'ACTIVE'
      AND action.action_type IN ('SEND_DM', 'SEND_DM_AND_REPLY_COMMENT')
      AND event.event_payload #>> '{entry,change,value,id}' ~ '^[0-9]{1,64}$'
    ON CONFLICT (webhook_event_id, automation_id, action_type) DO NOTHING;

    GET DIAGNOSTICS v_inserted = ROW_COUNT;

    INSERT INTO public.automation_execution_jobs (
        webhook_event_id, automation_id, owner_id, instagram_account_id,
        action_type, comment_id, recipient_id, message_text
    )
    SELECT
        event.id,
        automation.id,
        automation.owner_id,
        automation.instagram_account_id,
        'PUBLIC_REPLY',
        event.event_payload #>> '{entry,change,value,id}',
        event.event_payload #>> '{entry,change,value,from,id}',
        action.public_comment_reply_text
    FROM public.webhook_events AS event
    CROSS JOIN LATERAL pg_catalog.unnest(event.matched_automation_ids) AS matched(automation_id)
    JOIN public.automations AS automation
      ON automation.id = matched.automation_id
     AND automation.instagram_account_id = event.instagram_account_id
    JOIN public.automation_actions AS action ON action.automation_id = automation.id
    WHERE event.processing_status = 'COMPLETED'
      AND event.processing_outcome = 'MATCHED'
      AND automation.status = 'ACTIVE'
      AND action.action_type IN ('REPLY_COMMENT', 'SEND_DM_AND_REPLY_COMMENT')
      AND action.public_reply_enabled
      AND action.public_comment_reply_text IS NOT NULL
      AND event.event_payload #>> '{entry,change,value,id}' ~ '^[0-9]{1,64}$'
    ON CONFLICT (webhook_event_id, automation_id, action_type) DO NOTHING;

    GET DIAGNOSTICS v_public_inserted = ROW_COUNT;
    v_inserted := v_inserted + v_public_inserted;
    RETURN v_inserted;
END;
$$;

CREATE OR REPLACE FUNCTION public.claim_automation_execution_jobs(
    p_batch_size INTEGER,
    p_lease_seconds INTEGER
)
RETURNS TABLE (
    job_id UUID,
    webhook_event_id UUID,
    automation_id UUID,
    owner_id UUID,
    instagram_account_id UUID,
    action_type TEXT,
    comment_id TEXT,
    recipient_id TEXT,
    message_text TEXT,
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
    IF p_batch_size IS NULL OR p_batch_size NOT BETWEEN 1 AND 10
       OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 180 THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_CLAIM_LIMITS';
    END IF;

    UPDATE public.automation_execution_jobs
       SET status = 'FAILED', error_code = 'MAX_ATTEMPTS_EXCEEDED',
           completed_at = v_now, claim_token = NULL, claim_expires_at = NULL
     WHERE attempts >= 5
       AND (status = 'PENDING' OR (status = 'PROCESSING' AND claim_expires_at <= v_now));

    RETURN QUERY
    WITH candidates AS (
        SELECT id
        FROM public.automation_execution_jobs
        WHERE attempts < 5
          AND (next_attempt_at IS NULL OR next_attempt_at <= v_now)
          AND (status = 'PENDING' OR (status = 'PROCESSING' AND claim_expires_at <= v_now))
        ORDER BY created_at, id
        FOR UPDATE SKIP LOCKED
        LIMIT p_batch_size
    ), claimed AS (
        UPDATE public.automation_execution_jobs AS job
           SET status = 'PROCESSING', attempts = job.attempts + 1,
               claim_token = extensions.gen_random_uuid(),
               claim_expires_at = v_now + pg_catalog.make_interval(secs => p_lease_seconds),
               next_attempt_at = NULL
          FROM candidates
         WHERE job.id = candidates.id
        RETURNING job.*
    )
    SELECT id, webhook_event_id, automation_id, owner_id, instagram_account_id,
           action_type, comment_id, recipient_id, message_text, attempts, claim_token
    FROM claimed;
END;
$$;

CREATE OR REPLACE FUNCTION public.finish_automation_execution_job(
    p_job_id UUID,
    p_claim_token UUID,
    p_outcome TEXT,
    p_error_code TEXT DEFAULT NULL,
    p_error_message TEXT DEFAULT NULL,
    p_provider_response JSONB DEFAULT NULL
)
RETURNS TABLE (status TEXT, error_code TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
SET row_security = off
AS $$
DECLARE
    v_job public.automation_execution_jobs%ROWTYPE;
    v_status TEXT;
    v_error_code TEXT;
    v_next_attempt_at TIMESTAMPTZ;
BEGIN
    IF NOT (
        COALESCE(auth.role() = 'service_role', FALSE)
        OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE)
    ) THEN
        RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'SERVICE_ROLE_REQUIRED';
    END IF;
    IF p_outcome NOT IN ('SENT', 'SKIPPED', 'RETRYABLE_FAILURE', 'TERMINAL_FAILURE') THEN
        RAISE EXCEPTION USING ERRCODE = '22023', MESSAGE = 'INVALID_EXECUTION_OUTCOME';
    END IF;

    SELECT * INTO v_job
    FROM public.automation_execution_jobs
    WHERE id = p_job_id AND status = 'PROCESSING' AND claim_token = p_claim_token
      AND claim_expires_at > pg_catalog.clock_timestamp()
    FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION USING ERRCODE = '40001', MESSAGE = 'EXECUTION_CLAIM_LOST';
    END IF;

    IF p_outcome = 'SENT' THEN
        v_status := 'COMPLETED';
        v_error_code := NULL;
    ELSIF p_outcome = 'SKIPPED' THEN
        v_status := 'SKIPPED';
        v_error_code := p_error_code;
    ELSIF p_outcome = 'RETRYABLE_FAILURE' AND v_job.attempts < 5 THEN
        v_status := 'PENDING';
        v_error_code := COALESCE(p_error_code, 'EXECUTION_FAILED');
        v_next_attempt_at := pg_catalog.clock_timestamp()
            + pg_catalog.make_interval(secs => LEAST(30 * pg_catalog.power(2, GREATEST(v_job.attempts - 1, 0)), 900)::INTEGER);
    ELSE
        v_status := 'FAILED';
        v_error_code := COALESCE(p_error_code, 'EXECUTION_FAILED');
    END IF;

    RETURN QUERY
    UPDATE public.automation_execution_jobs
       SET status = v_status, error_code = v_error_code,
           error_message = CASE WHEN v_status = 'COMPLETED' THEN NULL ELSE p_error_message END,
           provider_response = p_provider_response,
           claim_token = NULL, claim_expires_at = NULL,
           next_attempt_at = v_next_attempt_at,
           completed_at = CASE WHEN v_status IN ('PENDING', 'PROCESSING') THEN NULL ELSE pg_catalog.clock_timestamp() END
     WHERE id = p_job_id
     RETURNING automation_execution_jobs.status, automation_execution_jobs.error_code;
END;
$$;

REVOKE ALL ON FUNCTION public.materialize_automation_execution_jobs()
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.materialize_automation_execution_jobs() TO service_role;
REVOKE ALL ON FUNCTION public.claim_automation_execution_jobs(INTEGER, INTEGER)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.claim_automation_execution_jobs(INTEGER, INTEGER) TO service_role;
REVOKE ALL ON FUNCTION public.finish_automation_execution_job(UUID, UUID, TEXT, TEXT, TEXT, JSONB)
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.finish_automation_execution_job(UUID, UUID, TEXT, TEXT, TEXT, JSONB) TO service_role;

COMMIT;
