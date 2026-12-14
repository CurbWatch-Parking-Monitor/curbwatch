// Optional browser monitoring. The demo also works from disk and without Sentry.
(() => {
  if (!/^https?:$/.test(location.protocol)) return;

  const base = new URL(".", document.currentScript.src);
  const page = location.pathname.includes("/privacy/") ? "privacy"
    : location.pathname.includes("/terms/") ? "terms" : "home";
  const pending = [];
  let sdk;

  // Use the public URL even when a proxy or a shared config points at localhost.
  function siteEnvironment(configured) {
    const host = location.hostname.toLowerCase().replace(/\.$/, "");
    if (["curbwatch.io", "www.curbwatch.io", "api.curbwatch.io"].includes(host)) return "production";
    if (host === "localhost" || host.endsWith(".localhost") || host.endsWith(".local") ||
        host === "[::1]" || host === "0.0.0.0" ||
        /^(?:127|10|192\.168|172\.(?:1[6-9]|2\d|3[01]))\./.test(host)) return "development";
    return configured === "production" ? "production" : "development";
  }

  function record(callback) {
    if (!sdk) {
      if (pending.length < 30) pending.push(callback);
      return;
    }
    try {
      callback(sdk);
    } catch {
      // A telemetry failure must not break a demo control.
    }
  }

  // Buffer startup failures and early taps while the SDK loads asynchronously.
  function earlyError(event) {
    const error = event.error ?? event.reason ?? new Error("Website startup error");
    record(sentry => sentry.captureException(error));
  }
  window.addEventListener("error", earlyError);
  window.addEventListener("unhandledrejection", earlyError);

  function track(name, source = "visitor") {
    record(sentry => {
      const attributes = { page, source };
      sentry.addBreadcrumb({ category: "website", message: name, data: attributes });
      sentry.startSpan({ name, op: "ui.action", attributes }, () => {});
    });
  }
  window.trackSite = track;

  // Record only known action names, never DOM text, link destinations or input values.
  function click(event) {
    const control = event.target.closest("a, button, summary");
    if (!control || control.closest(".sheet")) return;
    if (control.matches("a")) return track("link.open");
    if (control.matches("summary")) return track("faq.toggle");
    if (control.closest("form")) return track("dialog.close");
    if (["about", "faq"].includes(control.dataset.dialog)) track("dialog." + control.dataset.dialog);
    if (["theme", "start", "about-demo", "back", "next", "explore"].includes(control.id)) {
      track("button." + control.id);
    }
  }
  document.addEventListener("click", click, true);

  function loadBundle() {
    return new Promise((resolve, reject) => {
      const script = document.createElement("script");
      script.src = "https://browser.sentry-cdn.com/11.27.0/bundle.tracing.min.js";
      script.integrity = "sha384-nqXb4pXuthitOSAZfBkS2RVetynRS+r23kCRQFPeBALqyjommh8YQuL9ELos6lvW";
      script.crossOrigin = "anonymous";
      script.referrerPolicy = "no-referrer";
      script.onload = () => resolve(window.Sentry);
      script.onerror = reject;
      document.head.append(script);
    });
  }

  async function start() {
    const response = await fetch(new URL("site-config.json", base), {
      credentials: "omit", referrerPolicy: "no-referrer", signal: AbortSignal.timeout(5000)
    });
    if (!response.ok) return;
    const config = await response.json();
    const { dsn } = config;
    if (!dsn) return;
    const environment = siteEnvironment(config.environment);
    const release = config.release || (environment === "development" ? "curbwatch-landing@local" : undefined);
    const sentry = await loadBundle();
    sentry.init({
      dsn, environment, release,
      tracesSampleRate: 1,
      tracePropagationTargets: [],
      dataCollection: {
        userInfo: false, cookies: false, httpHeaders: false, urlQueryParams: false,
        httpBodies: false, stackFrameVariables: false, frameContextLines: 0
      },
      integrations: defaults => [
        ...defaults.filter(item => !["Breadcrumbs", "HttpContext"].includes(item.name)),
        sentry.browserTracingIntegration({
          beforeStartSpan: span => ({ ...span, name: "site." + page })
        })
      ],
      beforeBreadcrumb: crumb => crumb.category === "website" ? crumb : null,
      beforeSend(event) {
        delete event.user;
        delete event.request;
        for (const error of event.exception?.values ?? []) {
          if (environment === "production") error.value = "[Filtered]";
          for (const frame of error.stacktrace?.frames ?? []) {
            if (frame.filename) frame.filename = frame.filename.split(/[?#]/)[0];
          }
        }
        return event;
      }
    });
    sdk = sentry;
    sdk.setTag("site.page", page);
    pending.splice(0).forEach(record);
  }

  start().catch(() => {
    // Blocked SDK or missing configuration must never interrupt the site.
  }).finally(() => {
    window.removeEventListener("error", earlyError);
    window.removeEventListener("unhandledrejection", earlyError);
    if (!sdk) {
      delete window.trackSite;
      pending.length = 0;
      document.removeEventListener("click", click, true);
    }
  });
})();
