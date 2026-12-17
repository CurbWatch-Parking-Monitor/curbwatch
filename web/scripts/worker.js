self.addEventListener("install", (e) =>
  e.waitUntil(
    caches
      .open(CACHE)
      .then((c) =>
        c.addAll(FILES.map((path) => new Request(path, { cache: "reload" }))),
      ),
  ),
);
self.addEventListener("activate", (e) =>
  e.waitUntil(
    (async () => {
      for (const name of await caches.keys())
        if (name.startsWith("cw-shell-") && name !== CACHE)
          await caches.delete(name);
      await self.clients.claim();
    })(),
  ),
);
self.addEventListener("message", (e) => {
  if (e.data === "update") e.waitUntil(self.skipWaiting());
});
self.addEventListener("fetch", (e) => {
  const u = new URL(e.request.url);
  if (e.request.method !== "GET" || u.origin !== location.origin || u.search)
    return;
  const path = u.pathname === "/" ? "/index.html" : u.pathname;
  if (!FILES.includes(path)) return;
  e.respondWith(
    caches
      .open(CACHE)
      .then(async (c) => (await c.match(path)) || fetch(e.request)),
  );
});
self.addEventListener("push", (e) => {
  const { title, body, tag, page, kind } = e.data.json();
  e.waitUntil(
    self.registration.showNotification(title, {
      body,
      tag,
      icon: "/icon-192.png",
      data: { page, kind },
    }),
  );
});
self.addEventListener("notificationclick", (e) => {
  e.notification.close();
  const data = e.notification.data;
  const page = (data?.page ?? data) === "parked" ? "parked" : "vehicles";
  const local =
    data === "parked" &&
    /^parking-(rise|ending|ended)$/.test(e.notification.tag);
  const kind = local ? e.notification.tag.slice(8) : data?.kind;
  e.waitUntil(
    (async () => {
      for (const client of await clients.matchAll({ type: "window" })) {
        if (new URL(client.url).pathname === "/") {
          await client.focus();
          client.postMessage({ page, kind, local });
          return;
        }
      }
      const opened = await clients.openWindow(
        page === "vehicles" ? "/#settings/tickets" : "/#parked",
      );
      opened?.postMessage({ page, kind, local });
    })(),
  );
});
