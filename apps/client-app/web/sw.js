const CACHE_VERSION = 'movie-platform-v4';
const APP_SHELL_CACHE = `${CACHE_VERSION}-shell`;
const RUNTIME_CACHE = `${CACHE_VERSION}-runtime`;
const ACTIVE_CACHES = new Set([APP_SHELL_CACHE, RUNTIME_CACHE]);
const MAX_RUNTIME_ENTRIES = 80;

const PRECACHE_URLS = [
  './index.html',
  './offline.html',
  './manifest.json',
  './favicon.png',
  './vendor/hls.min.js',
];

const NETWORK_FIRST_PATHS = new Set([
  '/main.dart.mjs',
  '/main.dart.wasm',
  '/main.dart.js',
  '/flutter_bootstrap.js',
  '/manifest.json',
  '/assets/assetmanifest.bin.json',
  '/assets/fontmanifest.json',
]);

function isExcludedRequest(url) {
  const lowerPath = url.pathname.toLowerCase();
  const lowerHref = url.href.toLowerCase();
  if (
    lowerPath === '/sw.js' ||
    lowerPath === '/flutter_service_worker.js'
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
    lowerPath.endsWith('.mp4') ||
    lowerPath.endsWith('.m4s') ||
    lowerPath.endsWith('.map')
  );
}

function isNetworkFirstAppEntry(pathname) {
  const lower = pathname.toLowerCase();
  if (NETWORK_FIRST_PATHS.has(lower)) {
    return true;
  }
  if (lower.endsWith('.part.js')) {
    return true;
  }
  return /^\/main\.dart\.[^/]+\.wasm$/.test(lower);
}

function isCacheFirstStaticAsset(pathname) {
  const lower = pathname.toLowerCase();
  return (
    lower.startsWith('/canvaskit/') ||
    lower.startsWith('/vendor/') ||
    lower.startsWith('/assets/fonts/') ||
    lower.startsWith('/assets/assets/fonts/') ||
    lower.startsWith('/icons/') ||
    lower === '/favicon.png'
  );
}

async function trimCacheEntries(cache, maxEntries) {
  const keys = await cache.keys();
  const overflow = keys.length - maxEntries;
  if (overflow <= 0) {
    return;
  }
  await Promise.all(keys.slice(0, overflow).map((key) => cache.delete(key)));
}

function cacheIfValid(cacheName, cacheKey, response) {
  if (response && response.status === 200 && response.type === 'basic') {
    const copy = response.clone();
    caches
      .open(cacheName)
      .then(async (cache) => {
        if (cacheName === RUNTIME_CACHE) {
          await cache.delete(cacheKey).catch(() => false);
        }
        await cache.put(cacheKey, copy);
        if (cacheName === RUNTIME_CACHE) {
          await trimCacheEntries(cache, MAX_RUNTIME_ENTRIES);
        }
      })
      .catch(() => undefined);
  }
}

function offlineResponse() {
  return new Response('Offline', {
    status: 503,
    statusText: 'Service Unavailable',
    headers: { 'Content-Type': 'text/plain; charset=utf-8' },
  });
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
          if (url.pathname === '/' || url.pathname === '/index.html') {
            cacheIfValid(APP_SHELL_CACHE, './index.html', response);
          }
          return response;
        })
        .catch(async () => {
          const offlinePage = await caches.match('./offline.html');
          if (offlinePage) {
            return offlinePage;
          }
          const cached = await caches.match('./index.html');
          return cached || offlineResponse();
        })
    );
    return;
  }

  if (isNetworkFirstAppEntry(url.pathname)) {
    event.respondWith(
      fetch(request)
        .then((response) => {
          cacheIfValid(RUNTIME_CACHE, request, response);
          return response;
        })
        .catch(async () => {
          const cached = await caches.match(request);
          return cached || offlineResponse();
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
        return fetch(request)
          .then((response) => {
            cacheIfValid(RUNTIME_CACHE, request, response);
            return response;
          })
          .catch(() => offlineResponse());
      })
    );
  }
});
