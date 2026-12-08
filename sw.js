// Service worker: เก็บไฟล์ของแอปไว้ในเครื่อง เพื่อให้เปิดแอปได้แม้ไม่มีสัญญาณ
// เปลี่ยนเลขเวอร์ชันทุกครั้งที่แก้ไฟล์ในรายการ SHELL เพื่อให้มือถือโหลดไฟล์ใหม่
const VERSION = 'gw-v1';
const SHELL = [
  './',
  './index.html',
  './firebase-config.js',
  './manifest.webmanifest',
  './icons/icon-192.png',
  './icons/icon-512.png',
  './vendor/firebase/firebase-app.js',
  './vendor/firebase/firebase-firestore.js',
  './vendor/firebase/firebase-auth.js'
];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(VERSION).then(c => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(keys => Promise.all(keys.filter(k => k !== VERSION).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});

self.addEventListener('fetch', e => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  const fonts = url.hostname === 'fonts.googleapis.com' || url.hostname === 'fonts.gstatic.com';
  if (url.origin !== self.location.origin && !fonts) return; // Firestore / Auth ไปที่เครือข่ายตามปกติ

  // หน้าเว็บและค่าตั้ง: ใช้ของใหม่จากเครือข่ายก่อน ถ้าไม่มีสัญญาณใช้ของที่เก็บไว้
  const fresh = req.mode === 'navigate' || url.pathname.endsWith('.html') || url.pathname.endsWith('firebase-config.js') || url.pathname.endsWith('/');
  if (fresh) {
    e.respondWith(fetch(req).then(res => {
      const copy = res.clone(); caches.open(VERSION).then(c => c.put(req, copy));
      return res;
    }).catch(() => caches.match(req, {ignoreSearch: true}).then(r => r || caches.match('./index.html'))));
    return;
  }
  // ไฟล์อื่น: ใช้ของที่เก็บไว้ก่อน แล้วอัปเดตเบื้องหลัง
  e.respondWith(caches.match(req).then(hit => {
    const net = fetch(req).then(res => {
      if (res && (res.ok || res.type === 'opaque')) { const copy = res.clone(); caches.open(VERSION).then(c => c.put(req, copy)); }
      return res;
    }).catch(() => hit);
    return hit || net;
  }));
});
