const tabs = ["risk", "parked", "vehicles", "search"] as const;
export type Tab = (typeof tabs)[number];

export const settingsPages: Record<string, string> = {
  home: "Settings",
  developer: "API & MCP",
  account: "Account",
  profile: "Profile",
  report: "Report a bug",
  monitor: "Ticket monitoring",
  history: "Parking history",
  plans: "Plan preview",
  tickets: "Ticket history",
};

// Fragments never reach Nginx. Validate the whole link even before sign-in.
export function appRoute(hash: string) {
  if (["", "#login", "#signup"].includes(hash)) return { tab: "risk" as const };
  // Older service workers may still open the former inbox on a ticket alert.
  if (hash === "#settings/inbox") return { settings: "tickets" };
  const [name, page, nonce, ...rest] = hash.slice(1).split("/");
  if (name === "settings") {
    const settings = page || "home";
    if (rest.length || !Object.hasOwn(settingsPages, settings)) return;
    if (
      nonce !== undefined &&
      (settings !== "developer" || !/^[\w-]{43}$/.test(nonce))
    )
      return;
    return { settings, nonce };
  }
  const tab = tabs.find((t) => t === name);
  if (tab && page === undefined) return { tab };
}
