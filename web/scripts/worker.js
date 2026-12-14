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
  const { title, body, tag, page } = e.data.json();
  e.waitUntil(
    self.registration.showNotification(title, {
      body,
      tag,
      icon: "/icon-192.png",
      data: page,
    }),
  );
});
self.addEventListener("notificationclick", (e) => {
  e.notification.close();
  const page = e.notification.data === "parked" ? "parked" : "vehicles";
  e.waitUntil(
    (async () => {
      for (const client of await clients.matchAll({ type: "window" })) {
        if (new URL(client.url).pathname === "/") {
          client.postMessage({ page });
          await client.focus();
          return;
        }
      }
      await clients.openWindow(
        page === "vehicles" ? "/#settings/inbox" : "/#parked",
      );
    })(),
  );
});
