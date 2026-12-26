const APP_SHELL_CACHE = 'mp-app-shell-v1.0.28';
const RUNTIME_CACHE = 'mp-runtime-v1.0.28';
const ACTIVE_CACHES = new Set([APP_SHELL_CACHE, RUNTIME_CACHE]);

const PRECACHE_URLS = [
  './index.html',
  './manifest.json',
  './favicon.png',
  './vendor/hls.min.js',
];

function isExcludedRequest(url) {
  const lowerPath = url.pathname.toLowerCase();
  const lowerHref = url.href.toLowerCase();
  if (
    lowerPath === '/sw.js' ||
    lowerPath === '/flutter_service_worker.js' ||
    lowerPath === '/flutter_bootstrap.js'
  ) {
    return true;
  }
  if (lowerPath.startsWith('/v1/') || lowerPath.includes('/v1/')) {
    return true;
  }
  if (lowerHref.includes('hls-proxy')) {
    return true;
  }
  return (
    lowerPath.endsWith('.m3u8') ||
    lowerPath.endsWith('.ts') ||
    lowerPath.endsWith('.mp4')
  );
}

function isCacheFirstStaticAsset(pathname) {
  const lower = pathname.toLowerCase();
  if (
    lower.startsWith('/canvaskit/') ||
    lower.startsWith('/vendor/') ||
    lower.startsWith('/assets/fonts/')
  ) {
    return true;
  }
  if (lower === '/main.dart.wasm') {
    return true;
  }
  return lower.startsWith('/main.dart.js') && !lower.endsWith('.map');
}

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(APP_SHELL_CACHE).then((cache) =>
      Promise.all(
        PRECACHE_URLS.map((url) =>
          cache.add(new Request(url, { cache: 'reload' })).catch(() => undefined)
        )
      )
    )
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) =>
        Promise.all(
          keys
            .filter((key) => !ACTIVE_CACHES.has(key))
            .map((key) => caches.delete(key))
        )
      )
      .then(() => self.clients.claim())
  );
});

self.addEventListener('message', (event) => {
  if (event.data && event.data.type === 'SKIP_WAITING') {
    self.skipWaiting();
  }
});

self.addEventListener('fetch', (event) => {
  const { request } = event;
  if (request.method !== 'GET') {
    return;
  }

  let url;
  try {
    url = new URL(request.url);
  } catch {
    return;
  }

  if (url.origin !== self.location.origin) {
    return;
  }

  if (isExcludedRequest(url)) {
    return;
  }

  if (request.mode === 'navigate') {
    event.respondWith(
      fetch(request)
        .then((response) => {
          if (
            response &&
            response.status === 200 &&
            response.type === 'basic' &&
            (url.pathname === '/' || url.pathname === '/index.html')
          ) {
            const copy = response.clone();
            caches
              .open(APP_SHELL_CACHE)
              .then((cache) => cache.put('./index.html', copy))
              .catch(() => undefined);
          }
          return response;
        })
        .catch(async () => {
          const cached = await caches.match('./index.html');
          if (cached) {
            return cached;
          }
          return new Response('Offline', {
            status: 503,
            statusText: 'Service Unavailable',
            headers: { 'Content-Type': 'text/plain; charset=utf-8' },
          });
        })
    );
    return;
  }

  if (isCacheFirstStaticAsset(url.pathname)) {
    event.respondWith(
      caches.match(request).then((cached) => {
        if (cached) {
          return cached;
        }
        return fetch(request).then((response) => {
          if (response && response.status === 200 && response.type === 'basic') {
            const copy = response.clone();
            caches
              .open(RUNTIME_CACHE)
              .then((cache) => cache.put(request, copy))
              .catch(() => undefined);
          }
          return response;
        });
      })
    );
  }
});
