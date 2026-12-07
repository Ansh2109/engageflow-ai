"use client";

import { useState } from "react";

export function SubscribeWebhooksButton({ accountId }: { accountId: string }) {
  const [state, setState] = useState<"idle" | "loading" | "success" | "error">("idle");
  const [message, setMessage] = useState("");

  async function subscribe() {
    setState("loading");
    setMessage("");
    try {
      const response = await fetch("/api/instagram/subscribe", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ accountId }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(payload.error ?? "SUBSCRIPTION_FAILED");
      setState("success");
      setMessage("Subscribed successfully.");
    } catch (error) {
      setState("error");
      setMessage(error instanceof Error ? error.message : "SUBSCRIPTION_FAILED");
    }
  }

  return (
    <div className="flex flex-col items-start gap-2">
      <button
        type="button"
        onClick={subscribe}
        disabled={state === "loading"}
        className="inline-flex h-9 items-center justify-center rounded-lg border border-primary/40 px-3 text-sm font-medium hover:bg-muted disabled:cursor-wait disabled:opacity-60"
      >
        {state === "loading" ? "Subscribing…" : "Subscribe to comment webhooks"}
      </button>
      {message && (
        <p className={state === "success" ? "text-xs text-emerald-400" : "text-xs text-rose-400"}>
          {message}
        </p>
      )}
    </div>
  );
}
