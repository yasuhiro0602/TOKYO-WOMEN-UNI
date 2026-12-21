/* 東女生のミカタ service worker（他大学 master 方式）
   - navigation: network-first（オフライン時はキャッシュの index.html）
   - 同一originのGET: stale-while-revalidate（キャッシュ即返し＋裏で更新）
   - 他origin（Firebase等）は素通し
   - courses-light.js / courses-rich-*.js は起動高速化のためプリキャッシュ対象外。
     初回取得時にキャッシュされ、以降は stale-while-revalidate で使う。
   VERSION はビルド時に index.html の MD5 先頭10桁を刻印する。 */
const VERSION = "f967efd145";
const CACHE_NAME = "tokyo-womens-" + VERSION;
const PRECACHE = [
  "./",
  "./index.html",
  "./manifest.webmanifest",
  "./splash-v4.jpg",
  "./campus-map.jpg",
  "./icons/icon-180.png",
  "./icons/icon-192.png",
  "./icons/icon-512.png",
  "./icons/icon-1024.png",
  "./favicon.ico",
  "./deferred-i18n.js",
  "./deferred-regplan.js",
  "./plan-meta.js"
];
self.addEventListener("install", (e) => {
  e.waitUntil(
    caches.open(CACHE_NAME)
      .then((c) => Promise.all(PRECACHE.map((u) => c.add(u).catch(() => null))))
      .then(() => self.skipWaiting())
  );
});
self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});
self.addEventListener("fetch", (e) => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return; /* Firebase等は素通し */
  if (req.mode === "navigate") {
    e.respondWith(
      fetch(req).then((res) => {
        const copy = res.clone();
        caches.open(CACHE_NAME).then((c) => c.put("./index.html", copy)).catch(() => {});
        return res;
      }).catch(() => caches.match("./index.html"))
    );
    return;
  }
  e.respondWith(
    caches.match(req).then((hit) => {
      const net = fetch(req).then((res) => {
        if (res && res.status === 200) {
          const copy = res.clone();
          caches.open(CACHE_NAME).then((c) => c.put(req, copy)).catch(() => {});
        }
        return res;
      }).catch(() => hit);
      return hit || net;
    })
  );
});
