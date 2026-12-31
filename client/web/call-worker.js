// CI injects the asset paths and a digest of the complete release.
const release = /*BUILD*/null;
const prefix = 'kitchentable-shell-';
const cacheName = prefix + release?.id;
const files = new Set(release?.paths ?? []);

self.addEventListener('install', event => event.waitUntil((async () => {
  if (release) {
    const cache = await caches.open(cacheName);
    // addAll commits atomically. Never activate a partially cached update.
    await cache.addAll(release.paths.map(path =>
      new Request(new URL(path, self.registration.scope), {cache: 'reload'})));
  }
  await self.skipWaiting();
})()));

self.addEventListener('fetch', event => {
  const request = event.request;
  if (!release || request.method !== 'GET' || !request.url.startsWith(self.registration.scope)) return;
  const url = new URL(request.url);
  const scope = new URL(self.registration.scope);
  let path = url.pathname.slice(scope.pathname.length);
  if (!path && request.mode === 'navigate') path = 'index.html';
  // OAuth, updates, APIs and third-party requests never enter this cache.
  if (!files.has(path)) return;
  event.respondWith((async () => {
    const cache = await caches.open(cacheName);
    return await cache.match(new URL(path, scope).href) ?? fetch(request);
  })());
});

self.addEventListener('activate', event => event.waitUntil((async () => {
  if (release) {
    for (const key of await caches.keys()) {
      if ((key.startsWith(prefix) && key !== cacheName) || key === 'kitchentable-offline-photos-v1') {
        await caches.delete(key);
      }
    }
  }
  await self.clients.claim();
})()));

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
  const en = (payload?.web_push === 8030 ? payload.notification?.lang : payload?.language) === 'en';
  if (payload?.web_push === 8030) payload = payload.notification?.data;
  if (payload?.type === 'call_ended') {
    event.waitUntil((async () => {
      if (payload.replace) {
        await self.registration.showNotification('KitchenTable', {
          tag: 'kitchentable-call', silent: true, body: en ? 'Call ended' : 'Звонок завершён', data: {id: payload.id}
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
  const messages = en
    ? {release: 'A new version of KitchenTable is available', contactApproval: 'Contact request', file: 'File', voice: 'Voice message', roundVideo: 'Video message', photo: 'Photo'}
    : {release: 'Вышла новая версия KitchenTable', contactApproval: 'Заявка на добавление абонента', file: 'Файл', voice: 'Голосовое сообщение', roundVideo: 'Видеокружок', photo: 'Фото'};
  const body = expired ? (en ? 'Missed call' : 'Пропущенный звонок') : call && en
    ? (payload.groupVideo === true ? 'Incoming group video call. Tap to answer.' :
       payload.voice === true ? 'Incoming voice call. Tap to answer.' :
       payload.voice === false ? 'Incoming video call. Tap to answer.' : 'Incoming call')
    : call
    ? (payload.groupVideo === true ? 'Входящий групповой видеозвонок. Нажмите, чтобы ответить.' :
       payload.voice === true ? 'Входящий голосовой звонок. Нажмите, чтобы ответить.' :
       payload.voice === false ? 'Входящий видеозвонок. Нажмите, чтобы ответить.' : 'Входящий звонок')
    : messages[payload?.type] || (en ? 'New message' : 'Новое сообщение');
  const notify = self.registration.showNotification('KitchenTable', {
    body,
    data: call ? {id: payload.id} : {},
    tag: expired ? 'kitchentable-missed' : call ? 'kitchentable-call' : payload?.type === 'release' ? 'kitchentable-release' : 'kitchentable-messages',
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
