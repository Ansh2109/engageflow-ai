BEGIN;

CREATE OR REPLACE FUNCTION public.claim_instagram_webhook_events(
    p_batch_size INTEGER, p_lease_seconds INTEGER
)
RETURNS TABLE (event_id UUID, external_event_id TEXT, event_type TEXT,
               event_payload JSONB, attempts INTEGER, claim_token UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' SET row_security = off
AS $$
DECLARE v_now TIMESTAMPTZ := pg_catalog.clock_timestamp();
BEGIN
    IF NOT (COALESCE(auth.role() = 'service_role', FALSE)
      OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE))
    THEN RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='SERVICE_ROLE_REQUIRED'; END IF;
    IF p_batch_size IS NULL OR p_batch_size NOT BETWEEN 1 AND 5
       OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 180
    THEN RAISE EXCEPTION USING ERRCODE='22023', MESSAGE='INVALID_CLAIM_LIMITS'; END IF;

    UPDATE public.webhook_events AS exhausted
       SET processing_status='FAILED', processing_outcome='TERMINAL_FAILURE',
           error_message='MAX_ATTEMPTS_EXCEEDED', processed_at=v_now,
           claim_token=NULL, claim_expires_at=NULL, next_attempt_at=NULL
     WHERE exhausted.attempts >= 5
       AND (exhausted.processing_status='PENDING'
         OR (exhausted.processing_status='PROCESSING' AND exhausted.claim_expires_at <= v_now));

    RETURN QUERY
    WITH candidates AS (
      SELECT event.id FROM public.webhook_events AS event
       WHERE event.attempts < 5
         AND (event.next_attempt_at IS NULL OR event.next_attempt_at <= v_now)
         AND (event.processing_status='PENDING'
           OR (event.processing_status='PROCESSING' AND event.claim_expires_at <= v_now))
       ORDER BY event.received_at, event.id FOR UPDATE SKIP LOCKED LIMIT p_batch_size
    ), claimed AS (
      UPDATE public.webhook_events AS event
         SET processing_status='PROCESSING', attempts=event.attempts+1,
             claim_token=extensions.gen_random_uuid(),
             claim_expires_at=v_now+pg_catalog.make_interval(secs=>p_lease_seconds),
             next_attempt_at=NULL
        FROM candidates WHERE event.id=candidates.id
      RETURNING event.id, event.external_event_id, event.event_type,
                event.event_payload, event.attempts, event.claim_token
    ) SELECT claimed.id, claimed.external_event_id, claimed.event_type,
             claimed.event_payload, claimed.attempts, claimed.claim_token FROM claimed;
END; $$;

CREATE OR REPLACE FUNCTION public.materialize_automation_execution_jobs()
RETURNS INTEGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' SET row_security = off
AS $$
DECLARE v_inserted INTEGER := 0; v_public_inserted INTEGER := 0;
BEGIN
    IF NOT (COALESCE(auth.role() = 'service_role', FALSE)
      OR COALESCE(pg_catalog.current_setting('role', true) = 'service_role', FALSE))
    THEN RAISE EXCEPTION USING ERRCODE='42501', MESSAGE='SERVICE_ROLE_REQUIRED'; END IF;

    INSERT INTO public.automation_execution_jobs
      (webhook_event_id, automation_id, owner_id, instagram_account_id,
       action_type, comment_id, recipient_id, message_text)
    SELECT event.id, automation.id, automation.owner_id, automation.instagram_account_id,
      'PRIVATE_REPLY', event.event_payload #>> '{entry,change,value,id}',
      event.event_payload #>> '{entry,change,value,from,id}', action.message_text
    FROM public.webhook_events AS event
    CROSS JOIN LATERAL pg_catalog.unnest(event.matched_automation_ids) AS matched(automation_id)
    JOIN public.automations AS automation
      ON automation.id = matched.automation_id::UUID
     AND automation.instagram_account_id = event.instagram_account_id
    JOIN public.automation_actions AS action ON action.automation_id = automation.id
    WHERE event.processing_status='COMPLETED' AND event.processing_outcome='MATCHED'
      AND automation.status='ACTIVE'
      AND action.action_type IN ('SEND_DM','SEND_DM_AND_REPLY_COMMENT')
      AND event.event_payload #>> '{entry,change,value,id}' ~ '^[0-9]{1,64}$'
    ON CONFLICT (webhook_event_id, automation_id, action_type) DO NOTHING;
    GET DIAGNOSTICS v_inserted = ROW_COUNT;

    INSERT INTO public.automation_execution_jobs
      (webhook_event_id, automation_id, owner_id, instagram_account_id,
       action_type, comment_id, recipient_id, message_text)
    SELECT event.id, automation.id, automation.owner_id, automation.instagram_account_id,
      'PUBLIC_REPLY', event.event_payload #>> '{entry,change,value,id}',
      event.event_payload #>> '{entry,change,value,from,id}', action.public_comment_reply_text
    FROM public.webhook_events AS event
    CROSS JOIN LATERAL pg_catalog.unnest(event.matched_automation_ids) AS matched(automation_id)
    JOIN public.automations AS automation
      ON automation.id = matched.automation_id::UUID
     AND automation.instagram_account_id = event.instagram_account_id
    JOIN public.automation_actions AS action ON action.automation_id = automation.id
    WHERE event.processing_status='COMPLETED' AND event.processing_outcome='MATCHED'
      AND automation.status='ACTIVE'
      AND action.action_type IN ('REPLY_COMMENT','SEND_DM_AND_REPLY_COMMENT')
      AND action.public_reply_enabled AND action.public_comment_reply_text IS NOT NULL
      AND event.event_payload #>> '{entry,change,value,id}' ~ '^[0-9]{1,64}$'
    ON CONFLICT (webhook_event_id, automation_id, action_type) DO NOTHING;
    GET DIAGNOSTICS v_public_inserted = ROW_COUNT;
    RETURN v_inserted + v_public_inserted;
END; $$;

COMMIT;
