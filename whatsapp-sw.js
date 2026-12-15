// Shows "Needs you" notifications for the WhatsApp inbox, also when the page is closed. It stores nothing.
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', (e) => e.waitUntil(self.clients.claim()));
const inbox = () => self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((all) => all.filter((c) => /^\/whatsapp(\.html)?$/.test(new URL(c.url).pathname)));
self.addEventListener('push', (e) => {
  let m = {}; try { m = e.data.json(); } catch { /* shown with the plain text below */ }
  e.waitUntil(inbox().then((open) => {
    if (open.some((c) => c.focused)) m.silent = true;               // they are already looking at the inbox (iPhones require every alert to be shown)
    return self.registration.showNotification(m.title || 'WhatsApp needs you', {
      body: m.body || 'Open the inbox to see it.', icon: 'apple-touch-icon.png', tag: m.chat ? 'wa-' + m.chat : 'wa-info', renotify: !m.silent, silent: !!m.silent,
      ...(m.silent ? {} : { vibrate: [200, 100, 200] }), data: { chat: m.chat || '' } });
  }));
});
self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const chat = (e.notification.data || {}).chat || '';
  e.waitUntil(inbox().then(async (open) => {
    if (open.length) { open[0].postMessage({ chat }); return open[0].focus(); }
    return self.clients.openWindow('whatsapp.html' + (chat ? '#' + chat : ''));
  }));
});
