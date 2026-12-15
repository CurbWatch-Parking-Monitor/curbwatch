import * as Sentry from "@sentry/angular";
import type { User } from "./store";
import type {
  ErrorEvent,
  ExhaustiveDataCollection,
  StackFrame,
} from "@sentry/angular";

// Allow only locations in our JS bundles. Stack traces can also contain blob
// URLs, query strings, source snippets and function names derived from input.
function bundleFrame(frame: StackFrame): StackFrame[] {
  if (!frame.filename || !URL.canParse(frame.filename, location.origin))
    return [];
  const url = new URL(frame.filename, location.origin);
  if (
    url.origin !== location.origin ||
    !/^\/(main|chunk|polyfills)(-[\w-]+)?\.js$/.test(url.pathname)
  )
    return [];
  return [
    {
      filename: url.pathname,
      lineno: frame.lineno,
      colno: frame.colno,
      in_app: true,
    },
  ];
}

function filterError(event: ErrorEvent): ErrorEvent | null {
  const error = event.exception?.values?.at(-1);
  if (!error) return null;
  const type = /^(Type|Reference|Syntax|Range|URI|Eval|Aggregate)?Error$/.test(
    error.type ?? "",
  )
    ? error.type
    : "Error";
  // Build a fresh event. Neither the message nor the original context is safe
  // to send for an app handling license plates, coordinates and account data.
  return {
    type: undefined,
    event_id: event.event_id,
    timestamp: event.timestamp,
    platform: event.platform,
    environment: event.environment,
    release: event.release,
    level: "error",
    exception: {
      values: [
        {
          type,
          value:
            error.value?.match(/^NG\d{4,5}\b/)?.[0] ?? "CurbWatch web error",
          mechanism: { type: "angular", handled: false },
          stacktrace: {
            frames: error.stacktrace?.frames?.flatMap(bundleFrame) ?? [],
          },
        },
      ],
    },
  };
}

export function sendReport(message: string, account: User) {
  const first = account.first_name.trim() || undefined;
  const last = account.last_name.trim() || undefined;
  const name = [first, last].filter(Boolean).join(" ") || undefined;
  const email = account.email.trim() || undefined;
  // Override the SDK's default page URL, which can contain a private consent link.
  // Only this feedback event gets the account, never the shared error scope.
  return Sentry.sendFeedback(
    { message, name, email, url: undefined },
    {
      includeReplay: false,
      captureContext: {
        user: {
          id: String(account.id),
          name,
          email,
          first_name: first,
          last_name: last,
        },
      },
    },
  );
}

export function configure(dsn: string, environment: string, release?: string) {
  Sentry.init({
    dsn,
    environment,
    release,
    defaultIntegrations: false,
    integrations: [
      Sentry.eventFiltersIntegration(),
      Sentry.dedupeIntegration(),
    ],
    sendClientReports: false,
    tracePropagationTargets: [],
    transportOptions: {
      fetchOptions: { credentials: "omit", referrerPolicy: "no-referrer" },
    },
    dataCollection: {
      userInfo: false,
      cookies: false,
      httpHeaders: false,
      httpBodies: [],
      urlQueryParams: false,
      stackFrameVariables: false,
      frameContextLines: 0,
      databaseQueryData: false,
      queues: false,
      graphQL: { document: false, variables: false },
      genAI: { inputs: false, outputs: false },
      mcp: { inputs: false, outputs: false },
    } satisfies ExhaustiveDataCollection,
    beforeSend: filterError,
  });
  return Sentry.createErrorHandler({ logErrors: false });
}
