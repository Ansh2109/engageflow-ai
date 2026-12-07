BEGIN;
CREATE OR REPLACE FUNCTION public.finish_instagram_webhook_event(
 p_event_id UUID,p_claim_token UUID,p_outcome TEXT,p_instagram_account_id UUID,
 p_matched_automation_ids UUID[],p_error_code TEXT)
RETURNS TABLE(processing_status TEXT,processing_outcome TEXT)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET row_security=off AS $$
DECLARE v_event public.webhook_events%ROWTYPE; v_status TEXT; v_outcome TEXT; v_next_attempt_at TIMESTAMPTZ; v_business_id TEXT;
BEGIN
 IF NOT (COALESCE(auth.role()='service_role',FALSE) OR COALESCE(pg_catalog.current_setting('role',true)='service_role',FALSE)) THEN RAISE EXCEPTION USING ERRCODE='42501',MESSAGE='SERVICE_ROLE_REQUIRED'; END IF;
 IF p_outcome NOT IN ('MATCHED','NO_MATCH','IGNORED','RETRYABLE_FAILURE','TERMINAL_FAILURE') OR p_matched_automation_ids IS NULL OR (p_outcome='MATCHED' AND pg_catalog.cardinality(p_matched_automation_ids)=0) OR (p_outcome<>'MATCHED' AND pg_catalog.cardinality(p_matched_automation_ids)<>0) THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='INVALID_EVENT_OUTCOME'; END IF;
 SELECT event.* INTO v_event FROM public.webhook_events AS event WHERE event.id=p_event_id AND event.processing_status='PROCESSING' AND event.claim_token=p_claim_token AND event.claim_expires_at>pg_catalog.clock_timestamp() FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION USING ERRCODE='40001',MESSAGE='WEBHOOK_CLAIM_LOST'; END IF;
 v_business_id:=v_event.event_payload #>> '{entry,id}';
 IF p_outcome IN ('MATCHED','NO_MATCH') AND NOT EXISTS (SELECT 1 FROM public.instagram_accounts AS account WHERE account.id=p_instagram_account_id AND account.instagram_business_id=v_business_id AND account.connection_status='CONNECTED') THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='INVALID_EVENT_ACCOUNT_MAPPING'; END IF;
 IF p_outcome='MATCHED' AND EXISTS (SELECT 1 FROM pg_catalog.unnest(p_matched_automation_ids) AS matched(id) LEFT JOIN public.automations AS automation ON automation.id=matched.id AND automation.instagram_account_id=p_instagram_account_id AND automation.status='ACTIVE' WHERE automation.id IS NULL) THEN RAISE EXCEPTION USING ERRCODE='22023',MESSAGE='INVALID_MATCHED_AUTOMATION'; END IF;
 IF p_outcome='RETRYABLE_FAILURE' AND v_event.attempts<5 THEN v_status='PENDING';v_outcome='RETRYABLE_FAILURE';v_next_attempt_at=pg_catalog.clock_timestamp()+pg_catalog.make_interval(secs=>LEAST(30*pg_catalog.power(2,GREATEST(v_event.attempts-1,0)),900)::INTEGER);
 ELSIF p_outcome IN ('RETRYABLE_FAILURE','TERMINAL_FAILURE') THEN v_status='FAILED';v_outcome='TERMINAL_FAILURE';
 ELSIF p_outcome='IGNORED' THEN v_status='IGNORED';v_outcome='IGNORED';
 ELSE v_status='COMPLETED';v_outcome=p_outcome; END IF;
 RETURN QUERY UPDATE public.webhook_events AS event SET instagram_account_id=p_instagram_account_id,processing_status=v_status,processing_outcome=v_outcome,matched_automation_ids=p_matched_automation_ids,error_message=CASE WHEN v_status IN ('COMPLETED','IGNORED') THEN NULL ELSE COALESCE(p_error_code,'PROCESSING_FAILED') END,processed_at=CASE WHEN v_status='PENDING' THEN NULL ELSE pg_catalog.clock_timestamp() END,claim_token=NULL,claim_expires_at=NULL,next_attempt_at=v_next_attempt_at WHERE event.id=p_event_id RETURNING event.processing_status,event.processing_outcome;
END;$$;
COMMIT;
