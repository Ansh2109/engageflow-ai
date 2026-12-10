# EngageFlow AI — Project Status

## What this project is

EngageFlow AI is an Instagram automation dashboard. It connects an Instagram professional account, receives Instagram events through Meta webhooks, matches comments against automation rules, and prepares a private reply or public comment reply.

The first target automation is:

> When someone comments `LINK` on a selected Reel, prepare a private reply and an optional public reply.

## Completed

- Supabase database connected.
- Instagram account connection flow implemented.
- Meta webhook callback configured.
- Instagram `comments` webhook subscribed.
- Instagram `live_comments` webhook subscribed for future Live-comment support.
- Instagram `messages` webhook subscribed for messaging events.
- Webhook event ingestion implemented.
- Canonical Meta comment payload parsing fixed.
- Duplicate-event protection and processing leases implemented.
- Comment keyword matching implemented.
- Reel/media ownership verification implemented.
- Automation lifecycle implemented: Draft, Active, and Paused.
- Activation readiness checks implemented.
- Durable execution-job queue implemented.
- Retry and idempotency protections implemented.
- Vercel Hobby-compatible daily cron routes configured.
- Activity logging implemented.
- Dry-run executor implemented.
- The `LINK` comment was successfully matched with `matched: 1`.
- Dry-run activity records were created for Private Reply and Public Reply.
- No real Instagram message was sent during testing.
- The automation is currently Active for `@man_vs_tech`.

## Current safe operating mode

The environment remains:

```text
INSTAGRAM_AUTOMATION_EXECUTION_MODE=dry-run
```

In this mode, the complete event flow is tested, but replies are recorded as `skipped` and no real Meta message is sent.

## Meta app status

The Meta app is currently in Development/testing mode.

### Account

- Instagram account: `@man_vs_tech`
- The account has been added as a tester/developer.
- The tester invitation was accepted.

### Permissions

The required comment and messaging permissions are available for the test account:

- `instagram_business_manage_comments` — available/granted for testing.
- `instagram_business_manage_messages` — available/granted for testing.

Advanced Access/App Review is not yet complete. This is acceptable for testing the app with the account assigned to the app as a tester. Advanced Access is needed when the app will serve accounts outside the app roles or client businesses.

### Webhook fields

Subscribed:

- `comments`
- `live_comments`
- `messages`

Not currently required by the first Reel automation:

- `mentions`
- `message_edit`
- `message_reactions`
- `messaging_handover`
- `messaging_postbacks`
- `messaging_referral`
- `messaging_seen`
- `standby`
- `story_insights`

## App Review stage

The Meta App Review checklist is not fully submitted. The visible remaining sections are:

- Verification
- Allowed usage
- Data handling
- Reviewer instructions

The App Review page currently shows the app-settings section complete, while the other sections still need information if Advanced Access is requested.

## Remaining implementation work

### 1. Live private-DM delivery

The private-reply API helper has been added, but it still needs to be connected to the background executor. The executor must securely load the connected account token, call Meta, handle errors, and record the provider response.

### 2. Live public-reply delivery

The public comment-reply API helper exists, but live execution must be wired to the queue with explicit action checks and safe retry handling.

### 3. Live-mode verification

After the executor is integrated, one controlled test should be performed with a test comment. Only after that should the environment be changed from `dry-run` to `live`.

### 4. Production deployment

Deploy the completed executor code and confirm the Vercel deployment contains all required environment variables. Do not paste secret values into this document or chat.

### 5. Optional App Review submission

If the app will be used only by the owner/tester account, App Review can wait. If client or external accounts will use it, complete Verification, Allowed usage, Data handling, and Reviewer instructions, then submit the review.

## Verification result so far

The following end-to-end dry-run test passed:

1. A real Instagram comment webhook arrived.
2. The processor claimed the event.
3. The `LINK` keyword matched the Active automation.
4. Execution jobs were created.
5. Activity records were written as `skipped` because dry-run mode was enabled.
6. No public reply or private DM was sent.

## Important safety rule

Do not change `INSTAGRAM_AUTOMATION_EXECUTION_MODE` to `live` until live executor integration and a controlled test are complete.
