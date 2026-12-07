self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('push', event => {
  let message = null;
  try {
    message = event.data?.json() ?? null;
  } catch (_) {
    try {
      const text = event.data?.text();
      if (text) message = { body: text };
    } catch (_) {}
  }
  const scopePath = (() => {
    try {
      const p = new URL(self.registration.scope).pathname;
      return ['/app/order/', '/app/rider/'].includes(p) ? p : '/app/order/';
    } catch (_) {
      return '/app/order/';
    }
  })();
  const path = message && ['/app/order/', '/app/rider/'].includes(message.path)
    ? message.path
    : scopePath;
  const title = (message && typeof message.title === 'string' && message.title.trim())
    ? message.title.trim()
    : 'RUVO';
  const body = (message && typeof message.body === 'string' && message.body.trim())
    ? message.body.trim()
    : 'New RUVO update';
  event.waitUntil(self.registration.showNotification(title, {
    body,
    icon: path === '/app/rider/' ? '/app/icons/ruvo-rider-192.png' : '/app/icons/ruvo-order-192.png',
    data: { path },
  }));
});

self.addEventListener('notificationclick', event => {
  event.notification.close();
  const path = event.notification.data?.path;
  if (!['/app/order/', '/app/rider/'].includes(path)) return;
  event.waitUntil((async () => {
    const target = new URL(path, self.location.origin).href;
    const clients = await self.clients.matchAll({ type: 'window', includeUncontrolled: true });
    const existing = clients.find(client => {
      try {
        return new URL(client.url).pathname === path;
      } catch (_) {
        return client.url === target;
      }
    });
    if (existing) await existing.focus();
    else await self.clients.openWindow(target);
  })());
});
