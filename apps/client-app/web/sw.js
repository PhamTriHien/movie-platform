const CACHE_VERSION = 'movie-platform-v5';
const APP_SHELL_CACHE = `${CACHE_VERSION}-shell`;
const RUNTIME_CACHE = `${CACHE_VERSION}-runtime`;
const ACTIVE_CACHES = new Set([APP_SHELL_CACHE, RUNTIME_CACHE]);
const MAX_RUNTIME_ENTRIES = 80;

const PRECACHE_URLS = [
  './index.html',
  './offline.html',
  './manifest.json',
  './favicon.png',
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

async function hasBootableAppShell() {
  const bootstrap = await caches.match('./flutter_bootstrap.js');
  if (!bootstrap) {
    return false;
  }
  const [dartJs, dartMjs] = await Promise.all([
    caches.match('./main.dart.js'),
    caches.match('./main.dart.mjs'),
  ]);
  if (dartJs) {
    return true;
  }
  if (dartMjs) {
    const dartWasm = await caches.match('./main.dart.wasm');
    return Boolean(dartWasm);
  }
  return false;
}

async function resolveOfflineNavigation() {
  const cachedShell = await caches.match('./index.html');
  if (cachedShell && (await hasBootableAppShell())) {
    return cachedShell;
  }
  const offlinePage = await caches.match('./offline.html');
  if (offlinePage) {
    return offlinePage;
  }
  return cachedShell || offlineResponse();
}

function normalizeNotificationRoute(rawRoute) {
  if (typeof rawRoute !== 'string') {
    return '/';
  }
  const trimmed = rawRoute.trim();
  if (!trimmed) {
    return '/';
  }
  if (trimmed.startsWith('/')) {
    return trimmed;
  }
  try {
    const parsed = new URL(trimmed, self.location.origin);
    if (parsed.origin === self.location.origin) {
      return `${parsed.pathname}${parsed.search}${parsed.hash}` || '/';
    }
  } catch {
    return '/';
  }
  return '/';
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
          if (response.status >= 500) {
            return resolveOfflineNavigation();
          }
          if (url.pathname === '/' || url.pathname === '/index.html') {
            cacheIfValid(APP_SHELL_CACHE, './index.html', response);
          }
          return response;
        })
        .catch(() => resolveOfflineNavigation())
    );
    return;
  }

  if (isNetworkFirstAppEntry(url.pathname)) {
    event.respondWith(
      fetch(request)
        .then(async (response) => {
          if (response.status >= 500) {
            const cached = await caches.match(request);
            if (cached) {
              return cached;
            }
          }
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

self.addEventListener('push', (event) => {
  let title = 'Rạp Phim Trực Tuyến';
  let body = '';
  let route = '/';
  let icon = './icons/Icon-192.png';
  let badge = './favicon.png';
  let tag;
  let extraData = {};

  if (event.data) {
    let parsed = null;
    try {
      parsed = event.data.json();
    } catch {
      parsed = null;
    }
    if (parsed && typeof parsed === 'object') {
      if (typeof parsed.title === 'string' && parsed.title.trim()) {
        title = parsed.title.trim();
      }
      if (typeof parsed.body === 'string') {
        body = parsed.body.trim();
      }
      if (typeof parsed.route === 'string' && parsed.route.trim()) {
        route = normalizeNotificationRoute(parsed.route);
      } else if (
        parsed.data &&
        typeof parsed.data === 'object' &&
        typeof parsed.data.route === 'string'
      ) {
        route = normalizeNotificationRoute(parsed.data.route);
      }
      if (typeof parsed.icon === 'string' && parsed.icon.trim()) {
        icon = parsed.icon.trim();
      }
      if (typeof parsed.badge === 'string' && parsed.badge.trim()) {
        badge = parsed.badge.trim();
      }
      if (typeof parsed.tag === 'string' && parsed.tag.trim()) {
        tag = parsed.tag.trim();
      }
      if (parsed.data && typeof parsed.data === 'object') {
        extraData = parsed.data;
      }
    } else {
      try {
        const text = event.data.text();
        if (typeof text === 'string' && text.trim()) {
          body = text.trim();
        }
      } catch {
        // Ignore unreadable push payload.
      }
    }
  }

  const options = {
    body,
    icon,
    badge,
    data: {
      ...extraData,
      route,
    },
  };
  if (tag) {
    options.tag = tag;
  }

  event.waitUntil(self.registration.showNotification(title, options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const notificationData =
    event.notification &&
    event.notification.data &&
    typeof event.notification.data === 'object'
      ? event.notification.data
      : {};
  const route = normalizeNotificationRoute(notificationData.route);
  const targetUrl = new URL(route, self.location.origin).href;

  event.waitUntil(
    self.clients
      .matchAll({ type: 'window', includeUncontrolled: true })
      .then(async (windowClients) => {
        const sameOriginClients = windowClients.filter((client) => {
          try {
            return new URL(client.url).origin === self.location.origin;
          } catch {
            return false;
          }
        });
        const targetClient =
          sameOriginClients.find((client) => client.focused) ||
          sameOriginClients[0];
        if (targetClient) {
          if ('focus' in targetClient) {
            await targetClient.focus().catch(() => undefined);
          }
          if (
            targetClient.url !== targetUrl &&
            typeof targetClient.navigate === 'function'
          ) {
            await targetClient.navigate(targetUrl).catch(() => undefined);
          }
          return targetClient;
        }
        if (typeof self.clients.openWindow === 'function') {
          return self.clients.openWindow(targetUrl);
        }
        return undefined;
      })
  );
});
