self.addEventListener('install', () => self.skipWaiting());

self.addEventListener('push', event => {
  const message = event.data?.json();
  if (!message || !['/app/order/', '/app/rider/'].includes(message.path)) return;
  event.waitUntil(self.registration.showNotification(message.title, {
    body: message.body,
    icon: message.path === '/app/rider/' ? '/app/icons/ruvo-rider-192.png' : '/app/icons/ruvo-order-192.png',
    data: { path: message.path },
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
