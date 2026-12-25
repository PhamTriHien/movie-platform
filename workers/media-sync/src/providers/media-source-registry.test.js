import assert from 'node:assert/strict';
import test from 'node:test';
import { createMediaSourceRegistry } from './media-source-registry.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

test('MediaSourceRegistry reports enabled providers accurately and returns empty on zero adapters', async () => {
  const emptyRegistry = createMediaSourceRegistry({});
  assert.deepEqual(emptyRegistry.getEnabledProviders(), []);
  assert.deepEqual(await emptyRegistry.collectAllTitles(), {
    titles: [],
    errors: [],
    providersRun: [],
  });

  const fullRegistry = createMediaSourceRegistry({
    phimApiBaseUrl: 'https://phimapi.test',
    nguoncBaseUrl: 'https://nguonc.test',
    enableInternetArchive: true,
    externalCatalogApiUrl: 'https://external.test/catalog',
  });
  assert.deepEqual(fullRegistry.getEnabledProviders(), [
    'phimapi',
    'nguonc',
    'internet_archive',
    'external_catalog',
  ]);
});

test('MediaSourceRegistry aggregates successful providers and isolates partial provider failures', async () => {
  const originalFetch = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    const parsed = new URL(String(url));
    if (parsed.hostname === 'external.test') {
      assert.equal(init?.headers?.authorization, 'Bearer test-tmdb-key');
      return jsonResponse({
        items: [
          {
            slug: 'ext-movie-1',
            title: 'External Movie 1',
            externalSource: 'external_feed',
            externalId: 'ext-1',
          },
          {
            slug: 'missing-id-item',
            title: 'Should Be Filtered',
          },
        ],
      });
    }
    if (parsed.hostname === 'phimapi.test') {
      return jsonResponse({ message: 'upstream down' }, 503);
    }
    return jsonResponse({}, 404);
  };

  try {
    const registry = createMediaSourceRegistry({
      phimApiBaseUrl: 'https://phimapi.test',
      phimApiSyncPages: 1,
      externalCatalogApiUrl: 'https://external.test/v1/titles',
      tmdbApiKey: 'test-tmdb-key',
    });

    const result = await registry.collectAllTitles();
    assert.equal(result.titles.length, 1);
    assert.equal(result.titles[0].slug, 'ext-movie-1');
    assert.ok(result.providersRun.includes('external_catalog'));
    if (result.errors.length > 0) {
      assert.equal(result.errors[0].provider, 'phimapi');
    }
  } finally {
    globalThis.fetch = originalFetch;
  }
});
