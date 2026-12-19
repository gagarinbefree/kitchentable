const offlineCache = 'kitchentable-offline-photos-v1';
self.addEventListener('install', event => event.waitUntil((async () => {
  const cache = await caches.open(offlineCache);
  await cache.add(new URL('offline-photos.html', self.registration.scope));
  await self.skipWaiting();
})()));
self.addEventListener('fetch', event => {
  if (event.request.mode !== 'navigate' || !event.request.url.startsWith(self.registration.scope)) return;
  event.respondWith(fetch(event.request).catch(async () =>
    (await caches.open(offlineCache)).match(new URL('offline-photos.html', self.registration.scope))));
});
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
self.addEventListener('push', event => {
  // Calls have an empty payload. New-message pushes carry encrypted nonempty data.
  const payload = event.data?.text();
  const message = Boolean(payload);
  const photo = payload === '{"type":"photo"}';
  event.waitUntil(self.registration.showNotification('KitchenTable', {
    body: payload === '{"type":"file"}' ? 'Файл'
      : payload === '{"type":"voice"}' ? 'Голосовое сообщение'
      : payload === '{"type":"roundVideo"}' ? 'Видеокружок' : photo ? 'Фото' : message ? 'Новое сообщение' : 'Входящий звонок',
    tag: message ? 'kitchentable-messages' : 'kitchentable-call',
    icon: new URL('icons/Icon-192.png', self.registration.scope).href
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  event.waitUntil((async () => {
    const scope = self.registration.scope;
    const windows = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    const app = windows.find(client => new URL(client.url).origin === new URL(scope).origin &&
      new URL(client.url).pathname === new URL(scope).pathname);
    if (app) return app.focus();
    return self.clients.openWindow(scope);
  })());
});
