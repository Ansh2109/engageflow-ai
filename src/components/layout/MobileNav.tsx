"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";
import { useState } from "react";
import { Zap, Menu, X, LayoutDashboard, Activity, Settings, LogOut } from "lucide-react";
import { Instagram } from "@/components/icons/Instagram";
import { signOut } from "@/app/(auth)/actions";

const navItems = [
  { href: "/dashboard", label: "Dashboard", Icon: LayoutDashboard },
  { href: "/automations", label: "Automations", Icon: Zap },
  { href: "/activity", label: "Activity Logs", Icon: Activity },
  { href: "/instagram", label: "Instagram Account", Icon: Instagram },
  { href: "/settings", label: "Settings", Icon: Settings },
];

export function MobileNav() {
  const [open, setOpen] = useState(false);
  const pathname = usePathname();

  return (
    <div className="md:hidden">
      {/* Top bar */}
      <div className="h-16 flex items-center justify-between px-4 border-b border-sidebar-border bg-sidebar text-sidebar-foreground shadow-sm">
        <Link href="/dashboard" className="flex items-center gap-2.5 font-bold">
          <span className="flex h-8 w-8 items-center justify-center rounded-lg bg-sidebar-primary text-sidebar-primary-foreground">
            <Zap className="h-4 w-4" />
          </span>
          EngageFlow
        </Link>
        <button
          onClick={() => setOpen((o) => !o)}
          aria-label="Toggle menu"
          className="p-2 rounded-lg hover:bg-sidebar-accent text-sidebar-foreground/80 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring"
        >
          {open ? <X className="h-5 w-5" /> : <Menu className="h-5 w-5" />}
        </button>
      </div>

      {/* Drawer */}
      {open && (
        <div className="fixed inset-0 z-40 bg-foreground/35 backdrop-blur-sm" onClick={() => setOpen(false)}>
          <nav
            className="absolute left-0 top-16 w-72 bg-sidebar text-sidebar-foreground border-r border-sidebar-border h-screen py-5 px-3 flex flex-col gap-1 shadow-2xl"
            onClick={(e) => e.stopPropagation()}
          >
            {navItems.map(({ href, label, Icon }) => {
              const isActive =
                href === "/dashboard"
                  ? pathname === "/dashboard"
                  : pathname.startsWith(href);
              return (
                <Link
                  key={href}
                  href={href}
                  onClick={() => setOpen(false)}
                  className={`flex items-center gap-3 px-3 py-2.5 rounded-lg text-sm font-medium transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring ${
                    isActive
                      ? "bg-sidebar-primary text-sidebar-primary-foreground"
                      : "text-sidebar-foreground/65 hover:bg-sidebar-accent hover:text-sidebar-accent-foreground"
                  }`}
                >
                  <Icon className="h-4 w-4 shrink-0" />
                  {label}
                </Link>
              );
            })}
            <div className="pt-3 mt-auto border-t border-sidebar-border">
              <form action={signOut}>
                <button
                  type="submit"
                  className="w-full flex items-center gap-3 px-3 py-2.5 rounded-lg text-sm font-medium text-sidebar-foreground/65 hover:bg-sidebar-accent hover:text-sidebar-accent-foreground transition-colors cursor-pointer focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-sidebar-ring"
                >
                  <LogOut className="h-4 w-4 shrink-0" />
                  Sign out
                </button>
              </form>
            </div>
          </nav>
        </div>
      )}
    </div>
  );
}
