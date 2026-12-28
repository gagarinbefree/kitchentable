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
async function appWindows() {
  const scope = new URL(self.registration.scope);
  const clients = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
  return clients.filter(client => {
    const url = new URL(client.url);
    return url.origin === scope.origin &&
      (url.pathname === scope.pathname || url.pathname === scope.pathname + 'index.html');
  });
}

// Never accept a call from a notification. Flutter checks the authenticated
// subscriber's current call in Firestore before presenting the answer screen.
function wake(app) {
  app.postMessage({type: 'incoming-call'});
}

self.addEventListener('push', event => {
  const text = event.data?.text();
  let payload;
  try { payload = text ? JSON.parse(text) : {type: 'call'}; }
  catch { payload = {type: 'message'}; }
  if (payload?.web_push === 8030) payload = payload.notification?.data;
  if (payload?.type === 'call_ended') {
    event.waitUntil((async () => {
      if (payload.replace) {
        await self.registration.showNotification('KitchenTable', {
          tag: 'kitchentable-call', silent: true, body: 'Звонок завершён', data: {id: payload.id}
        });
        return;
      }
      const current = await self.registration.getNotifications({tag: 'kitchentable-call'});
      for (const notice of current) {
        if (notice.data?.id === payload.id) notice.close();
      }
    })());
    return;
  }
  const call = payload?.type === 'call';
  const expired = call && Number.isFinite(payload.expiresAt) && payload.expiresAt <= Date.now();
  const messages = {contactApproval: 'Заявка на добавление абонента', file: 'Файл', voice: 'Голосовое сообщение', roundVideo: 'Видеокружок', photo: 'Фото'};
  const body = expired ? 'Пропущенный звонок' : call
    ? (payload.voice === true ? 'Входящий голосовой звонок. Нажмите, чтобы ответить.' :
       payload.voice === false ? 'Входящий видеозвонок. Нажмите, чтобы ответить.' : 'Входящий звонок')
    : messages[payload?.type] || 'Новое сообщение';
  const notify = self.registration.showNotification('KitchenTable', {
    body,
    data: call ? {id: payload.id} : {},
    tag: expired ? 'kitchentable-missed' : call ? 'kitchentable-call' : 'kitchentable-messages',
    icon: new URL('icons/Icon-192.png', self.registration.scope).href
  });
  const wakeVisible = call && !expired ? appWindows().then(windows => {
    for (const app of windows) if (app.visibilityState === 'visible') wake(app);
  }).catch(() => {}) : null;
  event.waitUntil(Promise.all([notify, wakeVisible]));
});

self.addEventListener('notificationclick', event => {
  const call = event.notification.tag === 'kitchentable-call';
  event.notification.close();
  event.waitUntil((async () => {
    const windows = await appWindows();
    const app = windows.find(client => client.visibilityState === 'visible') || windows[0];
    if (app) {
      try {
        await app.focus();
        if (call) wake(app);
        return;
      } catch {
        // A suspended window can disappear while iOS is bringing it forward.
      }
    }
    return self.clients.openWindow(self.registration.scope);
  })());
});
