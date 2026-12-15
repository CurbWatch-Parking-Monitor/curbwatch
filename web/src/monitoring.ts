import { ErrorHandler } from "@angular/core";

async function startMonitoring() {
  const response = await fetch("/web-config.json", {
    credentials: "omit",
    referrerPolicy: "no-referrer",
    cache: "no-store",
    signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) return;
  const { dsn, environment, release } = await response.json();
  if (!dsn) return;
  const { configure, sendReport } = await import("./sentry");
  return { errors: configure(dsn, environment, release), sendReport };
}

// Start in parallel with Angular. Report early errors when ready and keep
// Angular's normal console behavior even offline or with monitoring disabled.
const monitoring = startMonitoring().catch(() => undefined);
export const bugReporter = monitoring.then(
  (client) => client?.sendReport ?? null,
);
const local = new ErrorHandler();
export const webErrors = {
  handleError(error: unknown) {
    local.handleError(error);
    void monitoring
      .then((client) => client?.errors.handleError(error))
      .catch(() => {});
  },
};
