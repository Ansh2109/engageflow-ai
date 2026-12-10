import "server-only";

import { createAdminClient } from "@/lib/supabase/server";
import { decryptToken } from "@/lib/crypto";
import {
  getMetaConfig,
  MetaApiError,
  replyToInstagramComment,
  sendPrivateReplyToInstagramComment,
} from "@/lib/instagram/meta";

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
 * Live Meta delivery is gated on INSTAGRAM_AUTOMATION_EXECUTION_MODE=live.
 * In dry-run mode the durable queue, claim lease, and audit trail are
 * exercised without sending any message to Meta.
 */
function executionMode(): "dry-run" | "live" {
  return process.env.INSTAGRAM_AUTOMATION_EXECUTION_MODE === "live"
    ? "live"
    : "dry-run";
}

async function loadAccountAccessToken(
  instagramAccountId: string,
): Promise<{ accessToken: string } | null> {
  const admin = createAdminClient();

  const { data: account, error: accountError } = await admin
    .from("instagram_accounts")
    .select(
      "id, instagram_business_id, connection_id, unified_connection_id, connection_status",
    )
    .eq("id", instagramAccountId)
    .maybeSingle();

  if (accountError || !account) return null;

  let connection:
    | { encrypted_access_token: string; connection_status: string; login_type?: string }
    | null = null;

  if (account.unified_connection_id) {
    const { data } = await admin
      .from("instagram_unified_login_connections")
      .select("encrypted_access_token, connection_status")
      .eq("id", account.unified_connection_id)
      .maybeSingle();
    connection = data ?? null;
  } else if (account.connection_id) {
    const { data } = await admin
      .from("instagram_business_connections")
      .select("encrypted_access_token, connection_status, login_type")
      .eq("id", account.connection_id)
      .maybeSingle();
    if (data && data.login_type !== "UNIFIED_LOGIN") return null;
    connection = data ?? null;
  }

  if (!connection || connection.connection_status !== "CONNECTED") return null;

  const accessToken = decryptToken(connection.encrypted_access_token);
  return { accessToken };
}

function isRetryableMetaError(error: unknown): boolean {
  if (error instanceof MetaApiError) {
    if (error.code === "meta_token_invalid") return false;
    if (error.code === "meta_post_outcome_unknown") return true;
    return true;
  }
  return true;
}

async function sendLiveReply(
  accessToken: string,
  job: ClaimedExecutionJob,
): Promise<{ id: string }> {
  const config = getMetaConfig();
  if (job.action_type === "PRIVATE_REPLY") {
    return sendPrivateReplyToInstagramComment(
      config,
      accessToken,
      job.comment_id,
      job.message_text,
    );
  }
  return replyToInstagramComment(
    config,
    accessToken,
    job.comment_id,
    job.message_text,
  );
}

async function finishJob(
  admin: ExecutionAdmin,
  job: ClaimedExecutionJob,
  outcome: JobOutcome,
  errorCode: string | null,
  errorMessage: string | null,
  providerResponse: string | null,
) {
  const { data, error } = await admin.rpc("finish_automation_execution_job", {
    p_job_id: job.job_id,
    p_claim_token: job.claim_token,
    p_outcome: outcome,
    p_error_code: errorCode,
    p_error_message: errorMessage,
    p_provider_response: providerResponse,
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
    "materialize_automation_execution_jobs",
  );
  if (materializeError) throw materializeError;

  const { data, error: claimError } = await admin.rpc(
    "claim_automation_execution_jobs",
    {
      p_batch_size: DEFAULT_BATCH_SIZE,
      p_lease_seconds: DEFAULT_LEASE_SECONDS,
    },
  );
  if (claimError) throw claimError;

  const jobs = (data ?? []) as ClaimedExecutionJob[];
  let skipped = 0;
  let sent = 0;
  let blockedLive = 0;
  let failed = 0;

  for (const job of jobs) {
    const liveMode = executionMode() === "live";

    if (!liveMode) {
      const errorCode = "DRY_RUN";
      const errorMessage =
        "Execution was verified in dry-run mode; no Meta API request was made.";
      await finishJob(admin, job, "SKIPPED", errorCode, errorMessage, null);
      await logActivity(admin, job, "SKIPPED", errorCode, errorMessage);
      skipped += 1;
      continue;
    }

    const tokenResult = await loadAccountAccessToken(job.instagram_account_id);
    if (!tokenResult) {
      const errorCode = "ACCOUNT_TOKEN_UNAVAILABLE";
      const errorMessage =
        "No valid access token found for the Instagram account.";
      await finishJob(
        admin,
        job,
        "TERMINAL_FAILURE",
        errorCode,
        errorMessage,
        null,
      );
      await logActivity(admin, job, "FAILED", errorCode, errorMessage);
      failed += 1;
      continue;
    }

    try {
      const reply = await sendLiveReply(tokenResult.accessToken, job);
      const providerResponse = JSON.stringify(reply);
      await finishJob(admin, job, "SENT", null, null, providerResponse);
      await logActivity(admin, job, "SENT", null, null);
      sent += 1;
    } catch (error) {
      const retryable = isRetryableMetaError(error);
      const errorCode =
        error instanceof MetaApiError ? error.code : "unexpected_error";
      const errorMessage =
        error instanceof Error ? error.message : String(error);

      if (errorCode === "meta_token_invalid") {
        try {
          const adminClient = createAdminClient();
          await adminClient
            .from("instagram_accounts")
            .update({ connection_status: "EXPIRED" })
            .eq("id", job.instagram_account_id);
        } catch {
          // Best effort: do not fail the job because status marking failed.
        }
      }

      const outcome = retryable ? "RETRYABLE_FAILURE" : "TERMINAL_FAILURE";
      await finishJob(
        admin,
        job,
        outcome,
        errorCode,
        errorMessage,
        null,
      );
      await logActivity(admin, job, "FAILED", errorCode, errorMessage);

      if (retryable) blockedLive += 1;
      else failed += 1;
    }
  }

  return {
    materialized: Number(materialized ?? 0),
    claimed: jobs.length,
    skipped,
    sent,
    blockedLive,
    failed,
  };
}
