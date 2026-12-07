import "server-only";

import { createAdminClient } from "@/lib/supabase/server";

const DEFAULT_BATCH_SIZE = 10;
const DEFAULT_LEASE_SECONDS = 60;

type ClaimedExecutionJob = {
  job_id: string;
  webhook_event_id: string;
  automation_id: string;
  owner_id: string;
  instagram_account_id: string;
  action_type: "PRIVATE_REPLY" | "PUBLIC_REPLY";
  comment_id: string;
  recipient_id: string | null;
  message_text: string;
  attempts: number;
  claim_token: string;
};

type JobOutcome = "SENT" | "SKIPPED" | "RETRYABLE_FAILURE" | "TERMINAL_FAILURE";

type ExecutionAdmin = {
  rpc: (
    functionName: string,
    params?: Record<string, unknown>,
  ) => Promise<{ data: unknown; error: unknown }>;
  from: (table: "activity_logs") => {
    insert: (row: Record<string, unknown>) => Promise<{ error: unknown }>;
  };
};

/**
 * Live Meta delivery deliberately remains disabled until the connected token
 * type and the official private-reply endpoint have been verified. A dry-run
 * proves the durable queue, claim lease, and audit trail without sending a DM.
 */
function executionMode(): "dry-run" | "live" {
  return process.env.INSTAGRAM_AUTOMATION_EXECUTION_MODE === "live"
    ? "live"
    : "dry-run";
}

async function finishJob(
  admin: ExecutionAdmin,
  job: ClaimedExecutionJob,
  outcome: JobOutcome,
  errorCode: string | null,
  errorMessage: string | null,
) {
  const { data, error } = await admin.rpc("finish_automation_execution_job", {
    p_job_id: job.job_id,
    p_claim_token: job.claim_token,
    p_outcome: outcome,
    p_error_code: errorCode,
    p_error_message: errorMessage,
    p_provider_response: null,
  });
  if (error) throw error;
  return data;
}

async function logActivity(
  admin: ExecutionAdmin,
  job: ClaimedExecutionJob,
  status: "SENT" | "FAILED" | "SKIPPED",
  errorCode: string | null,
  errorMessage: string | null,
) {
  const { error } = await admin.from("activity_logs").insert({
    owner_id: job.owner_id,
    instagram_account_id: job.instagram_account_id,
    automation_id: job.automation_id,
    webhook_event_id: job.webhook_event_id,
    event_type: "change:comments",
    action_type: job.action_type,
    status,
    recipient_id: job.recipient_id,
    error_code: errorCode,
    error_message: errorMessage,
    metadata: { comment_id: job.comment_id, attempt: job.attempts },
  });
  if (error) throw error;
}

export async function executeMatchedEvents() {
  const admin = createAdminClient() as unknown as ExecutionAdmin;
  const { data: materialized, error: materializeError } = await admin.rpc(
    "materialize_automation_execution_jobs"
  );
  if (materializeError) throw materializeError;

  const { data, error: claimError } = await admin.rpc(
    "claim_automation_execution_jobs",
    {
      p_batch_size: DEFAULT_BATCH_SIZE,
      p_lease_seconds: DEFAULT_LEASE_SECONDS,
    }
  );
  if (claimError) throw claimError;

  const jobs = (data ?? []) as ClaimedExecutionJob[];
  let skipped = 0;
  let blockedLive = 0;

  for (const job of jobs) {
    const liveMode = executionMode() === "live";
    const errorCode = liveMode
      ? "META_PRIVATE_REPLY_NOT_VERIFIED"
      : "DRY_RUN";
    const errorMessage = liveMode
      ? "Live delivery is disabled until Meta private-reply compatibility is verified."
      : "Execution was verified in dry-run mode; no Meta API request was made.";

    // Never substitute a generic Send API call for a comment private reply.
    await finishJob(admin, job, "SKIPPED", errorCode, errorMessage);
    await logActivity(admin, job, "SKIPPED", errorCode, errorMessage);

    if (liveMode) blockedLive += 1;
    else skipped += 1;
  }

  return {
    materialized: Number(materialized ?? 0),
    claimed: jobs.length,
    skipped,
    blockedLive,
  };
}
