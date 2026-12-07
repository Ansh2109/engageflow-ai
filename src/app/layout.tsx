import type { Metadata } from "next";
import "./globals.css";

export const metadata: Metadata = {
  title: {
    default: "EngageFlow AI — Instagram Automation",
    template: "%s | EngageFlow AI",
  },
  description:
    "Automate Instagram comments and DMs with keyword-triggered, rule-based automations. No AI key required.",
  keywords: ["Instagram automation", "DM automation", "comment automation"],
};

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" className="h-full antialiased">
      <body className="min-h-full flex flex-col bg-background text-foreground">
        {children}
      </body>
    </html>
  );
}
