BEGIN;

CREATE OR REPLACE FUNCTION public.claim_instagram_webhook_events(
 p_batch_size INTEGER,p_lease_seconds INTEGER)
RETURNS TABLE(event_id UUID,external_event_id TEXT,event_type TEXT,event_payload JSONB,attempts INTEGER,claim_token UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET row_security=off AS $$
DECLARE v_now TIMESTAMPTZ:=pg_catalog.clock_timestamp();
BEGIN
 IF NOT (COALESCE(auth.role()='service_role',FALSE) OR COALESCE(pg_catalog.current_setting('role',true)='service_role',FALSE)) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='SERVICE_ROLE_REQUIRED'; END IF;
 IF p_batch_size IS NULL OR p_batch_size NOT BETWEEN 1 AND 5 OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 180 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='INVALID_CLAIM_LIMITS'; END IF;
 UPDATE public.webhook_events AS exhausted SET processing_status='FAILED',processing_outcome='TERMINAL_FAILURE',error_message='MAX_ATTEMPTS_EXCEEDED',processed_at=v_now,claim_token=NULL,claim_expires_at=NULL,next_attempt_at=NULL WHERE exhausted.attempts>=5 AND (exhausted.processing_status='PENDING' OR (exhausted.processing_status='PROCESSING' AND exhausted.claim_expires_at<=v_now));
 RETURN QUERY WITH candidates AS (SELECT event.id FROM public.webhook_events AS event WHERE event.attempts<5 AND (event.next_attempt_at IS NULL OR event.next_attempt_at<=v_now) AND (event.processing_status='PENDING' OR (event.processing_status='PROCESSING' AND event.claim_expires_at<=v_now)) ORDER BY event.received_at,event.id FOR UPDATE SKIP LOCKED LIMIT p_batch_size), claimed AS (UPDATE public.webhook_events AS event SET processing_status='PROCESSING',attempts=event.attempts+1,claim_token=extensions.gen_random_uuid(),claim_expires_at=v_now+pg_catalog.make_interval(secs=>p_lease_seconds),next_attempt_at=NULL FROM candidates WHERE event.id=candidates.id RETURNING event.id,event.external_event_id,event.event_type,event.event_payload,event.attempts,event.claim_token) SELECT claimed.id,claimed.external_event_id,claimed.event_type,claimed.event_payload,claimed.attempts,claimed.claim_token::UUID FROM claimed;
END;$$;

CREATE OR REPLACE FUNCTION public.claim_automation_execution_jobs(p_batch_size INTEGER,p_lease_seconds INTEGER)
RETURNS TABLE(job_id UUID,webhook_event_id UUID,automation_id UUID,owner_id UUID,instagram_account_id UUID,action_type TEXT,comment_id TEXT,recipient_id TEXT,message_text TEXT,attempts INTEGER,claim_token UUID)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET row_security=off AS $$
DECLARE v_now TIMESTAMPTZ:=pg_catalog.clock_timestamp();
BEGIN
 IF NOT (COALESCE(auth.role()='service_role',FALSE) OR COALESCE(pg_catalog.current_setting('role',true)='service_role',FALSE)) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='SERVICE_ROLE_REQUIRED'; END IF;
 IF p_batch_size IS NULL OR p_batch_size NOT BETWEEN 1 AND 10 OR p_lease_seconds IS NULL OR p_lease_seconds NOT BETWEEN 30 AND 180 THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='INVALID_CLAIM_LIMITS'; END IF;
 UPDATE public.automation_execution_jobs AS expired SET status='FAILED',error_code='MAX_ATTEMPTS_EXCEEDED',completed_at=v_now,claim_token=NULL,claim_expires_at=NULL WHERE expired.attempts>=5 AND (expired.status='PENDING' OR (expired.status='PROCESSING' AND expired.claim_expires_at<=v_now));
 RETURN QUERY WITH candidates AS (SELECT job.id FROM public.automation_execution_jobs AS job WHERE job.attempts<5 AND (job.next_attempt_at IS NULL OR job.next_attempt_at<=v_now) AND (job.status='PENDING' OR (job.status='PROCESSING' AND job.claim_expires_at<=v_now)) ORDER BY job.created_at,job.id FOR UPDATE SKIP LOCKED LIMIT p_batch_size),claimed AS (UPDATE public.automation_execution_jobs AS job SET status='PROCESSING',attempts=job.attempts+1,claim_token=extensions.gen_random_uuid(),claim_expires_at=v_now+pg_catalog.make_interval(secs=>p_lease_seconds),next_attempt_at=NULL FROM candidates WHERE job.id=candidates.id RETURNING job.*) SELECT claimed.id,claimed.webhook_event_id,claimed.automation_id,claimed.owner_id,claimed.instagram_account_id,claimed.action_type,claimed.comment_id,claimed.recipient_id,claimed.message_text,claimed.attempts,claimed.claim_token::UUID FROM claimed;
END;$$;

COMMIT;
