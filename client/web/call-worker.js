self.addEventListener('install', event => event.waitUntil(self.skipWaiting()));
self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
self.addEventListener('push', event => {
  event.waitUntil(self.registration.showNotification('KitchenTable', {
    body: 'Входящий звонок', tag: 'kitchentable-call',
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
