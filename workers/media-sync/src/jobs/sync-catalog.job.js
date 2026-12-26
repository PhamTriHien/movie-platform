import { Meilisearch } from 'meilisearch';
import { config } from '../config.js';
import { query, withTransaction } from '../db.js';
import { createMediaSourceRegistry } from '../providers/media-source-registry.js';

const MEILISEARCH_INDEX_SETTINGS = {
  searchableAttributes: ['title', 'originalTitle', 'synopsis'],
  filterableAttributes: ['type', 'genreSlugs', 'releaseYear', 'countryCode', 'status', 'externalSource'],
  sortableAttributes: ['releaseYear', 'rating'],
};

let appliedMeilisearchSettingsKey = '';

async function upsertGenres(client, titleId, genres) {
  if (!Array.isArray(genres) || genres.length === 0) {
    return;
  }

  for (const genre of genres) {
    if (!genre?.slug || !genre?.name) {
      continue;
    }
    const genreRes = await client.query(
      `INSERT INTO movie.genres (slug, name)
       VALUES ($1, $2)
       ON CONFLICT (slug)
       DO UPDATE SET name = EXCLUDED.name
       RETURNING id`,
      [String(genre.slug).trim(), String(genre.name).trim()]
    );
    const genreId = genreRes.rows[0]?.id;
    if (genreId) {
      await client.query(
        `INSERT INTO movie.title_genres (title_id, genre_id)
         VALUES ($1, $2)
         ON CONFLICT (title_id, genre_id) DO NOTHING`,
        [titleId, genreId]
      );
    }
  }
}

async function upsertEpisodeAndAssets(client, titleId, titleType, seasonCache, ep) {
  if (!ep || !ep.slug || !Number.isInteger(ep.episodeNumber) || ep.episodeNumber < 1) {
    return;
  }

  let seasonId = null;
  if (titleType === 'series') {
    const seasonNumber = Number.isInteger(ep.seasonNumber) && ep.seasonNumber >= 1 ? ep.seasonNumber : 1;
    if (seasonCache.has(seasonNumber)) {
      seasonId = seasonCache.get(seasonNumber);
    } else {
      const seasonRes = await client.query(
        `INSERT INTO movie.seasons (title_id, season_number, name)
         VALUES ($1, $2, $3)
         ON CONFLICT (title_id, season_number)
         DO UPDATE SET name = COALESCE(movie.seasons.name, EXCLUDED.name)
         RETURNING id`,
        [titleId, seasonNumber, `Mùa ${seasonNumber}`]
      );
      seasonId = seasonRes.rows[0]?.id ?? null;
      if (seasonId) {
        seasonCache.set(seasonNumber, seasonId);
      }
    }
  }

  const existingEp = await client.query(
    `SELECT id
     FROM movie.episodes
     WHERE title_id = $1
       AND season_id IS NOT DISTINCT FROM $2
       AND episode_number = $3`,
    [titleId, seasonId, ep.episodeNumber]
  );

  let episodeId;
  if (existingEp.rowCount > 0) {
    episodeId = existingEp.rows[0].id;
    await client.query(
      `UPDATE movie.episodes
       SET title = $2,
           synopsis = $3,
           duration_seconds = $4,
           still_url = $5,
           is_free_preview = $6,
           status = 'published'
       WHERE id = $1`,
      [
        episodeId,
        String(ep.title || `Tập ${ep.episodeNumber}`),
        ep.synopsis ?? null,
        Number.isInteger(ep.durationSeconds) && ep.durationSeconds >= 0 ? ep.durationSeconds : 0,
        ep.stillUrl ?? null,
        Boolean(ep.isFreePreview),
      ]
    );
  } else {
    const insertedEp = await client.query(
      `INSERT INTO movie.episodes (
         title_id, season_id, episode_number, slug, title, synopsis,
         duration_seconds, still_url, is_free_preview, status
       )
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, 'published')
       ON CONFLICT (slug)
       DO UPDATE SET
         title = EXCLUDED.title,
         synopsis = EXCLUDED.synopsis,
         duration_seconds = EXCLUDED.duration_seconds,
         still_url = EXCLUDED.still_url,
         is_free_preview = EXCLUDED.is_free_preview,
         status = 'published'
       RETURNING id`,
      [
        titleId,
        seasonId,
        ep.episodeNumber,
        String(ep.slug),
        String(ep.title || `Tập ${ep.episodeNumber}`),
        ep.synopsis ?? null,
        Number.isInteger(ep.durationSeconds) && ep.durationSeconds >= 0 ? ep.durationSeconds : 0,
        ep.stillUrl ?? null,
        Boolean(ep.isFreePreview),
      ]
    );
    episodeId = insertedEp.rows[0]?.id;
  }

  if (!episodeId) {
    return;
  }

  const assets = Array.isArray(ep.mediaAssets) ? ep.mediaAssets : [];
  for (const asset of assets) {
    if (!asset?.manifestUrl || !asset?.providerName) {
      continue;
    }
    const providerType = asset.providerType === 'widevine_cenc' ? 'widevine_cenc' : 'external_hls';
    const providerName = String(asset.providerName).trim();

    const existingAsset = await client.query(
      `SELECT id
       FROM movie.media_assets
       WHERE episode_id = $1 AND provider_name = $2
       LIMIT 1`,
      [episodeId, providerName]
    );

    if (existingAsset.rowCount > 0) {
      await client.query(
        `UPDATE movie.media_assets
         SET provider_type = $2,
             provider_asset_id = $3,
             manifest_url = $4,
             drm_protected = $5,
             drm_license_url = $6,
             drm_key_id = $7,
             max_resolution = $8,
             audio_language = $9,
             headers_json = $10::jsonb,
             status = 'ready'
         WHERE id = $1`,
        [
          existingAsset.rows[0].id,
          providerType,
          asset.providerAssetId ?? null,
          String(asset.manifestUrl),
          Boolean(asset.drmProtected),
          asset.drmLicenseUrl ?? null,
          asset.drmKeyId ?? null,
          asset.maxResolution || '1080p',
          asset.audioLanguage || 'vi',
          JSON.stringify(asset.headers || {}),
        ]
      );
    } else {
      await client.query(
        `INSERT INTO movie.media_assets (
           episode_id, provider_type, provider_name, provider_asset_id,
           manifest_url, drm_protected, drm_license_url, drm_key_id,
           max_resolution, audio_language, headers_json, status
         )
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11::jsonb, 'ready')`,
        [
          episodeId,
          providerType,
          providerName,
          asset.providerAssetId ?? null,
          String(asset.manifestUrl),
          Boolean(asset.drmProtected),
          asset.drmLicenseUrl ?? null,
          asset.drmKeyId ?? null,
          asset.maxResolution || '1080p',
          asset.audioLanguage || 'vi',
          JSON.stringify(asset.headers || {}),
        ]
      );
    }
  }
}

async function ingestFromMediaSourceRegistry() {
  const registry = createMediaSourceRegistry(config);
  const { titles, errors } = await registry.collectAllTitles();

  for (const err of errors) {
    console.warn(`Provider ${err.provider} failed during sync: ${err.message}`);
  }

  if (titles.length === 0) {
    return 0;
  }

  let upserted = 0;
  await withTransaction(async (client) => {
    for (let idx = 0; idx < titles.length; idx += 1) {
      const item = titles[idx];
      if (!item?.slug || !item?.title || !item?.externalSource || !item?.externalId) {
        continue;
      }

      const savepointName = `sp_title_${idx}`;
      await client.query(`SAVEPOINT ${savepointName}`);
      try {
        const type = item.type === 'series' ? 'series' : 'movie';
        const titleRes = await client.query(
          `INSERT INTO movie.titles (
             slug, type, title, original_title, synopsis, release_year,
             country_code, age_rating, poster_url, backdrop_url, seo_meta,
             status, external_source, external_id
           )
           VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11::jsonb, 'published', $12, $13)
           ON CONFLICT (external_source, external_id)
           WHERE external_source IS NOT NULL AND external_id IS NOT NULL
           DO UPDATE SET
             type = EXCLUDED.type,
             title = EXCLUDED.title,
             original_title = EXCLUDED.original_title,
             synopsis = EXCLUDED.synopsis,
             release_year = EXCLUDED.release_year,
             country_code = EXCLUDED.country_code,
             poster_url = EXCLUDED.poster_url,
             backdrop_url = EXCLUDED.backdrop_url,
             seo_meta = EXCLUDED.seo_meta,
             status = 'published'
           RETURNING id`,
          [
            String(item.slug),
            type,
            String(item.title),
            item.originalTitle ?? null,
            item.synopsis ?? null,
            Number.isInteger(item.releaseYear) ? item.releaseYear : null,
            item.countryCode ?? null,
            item.ageRating ?? null,
            item.posterUrl ?? null,
            item.backdropUrl ?? null,
            JSON.stringify(item.seoMeta || {}),
            String(item.externalSource),
            String(item.externalId),
          ]
        );

        const titleId = titleRes.rows[0]?.id;
        if (!titleId) {
          await client.query(`RELEASE SAVEPOINT ${savepointName}`);
          continue;
        }

        await upsertGenres(client, titleId, item.genres);

        const seasonCache = new Map();
        const episodes = Array.isArray(item.episodes) ? item.episodes : [];
        for (const ep of episodes) {
          await upsertEpisodeAndAssets(client, titleId, type, seasonCache, ep);
        }

        await client.query(`RELEASE SAVEPOINT ${savepointName}`);
        upserted += 1;
      } catch (err) {
        await client.query(`ROLLBACK TO SAVEPOINT ${savepointName}`);
        await client.query(`RELEASE SAVEPOINT ${savepointName}`);
        console.warn(
          `Skipping title "${item.slug}" (${item.externalSource}:${item.externalId}) during catalog sync: ${err?.message || err}`
        );
      }
    }
  });

  return upserted;
}

export async function runSyncCatalogJob() {
  if (!config.databaseUrl) {
    console.log('Skipping catalog sync: DATABASE_URL is not configured.');
    return { syncedTitles: 0, externalIngested: 0, meilisearchIndexed: 0 };
  }

  const externalIngested = await ingestFromMediaSourceRegistry();

  const titlesResult = await query(
    `SELECT
       t.id,
       t.slug,
       t.type,
       t.title,
       t.original_title,
       t.synopsis,
       t.release_year,
       t.country_code,
       t.age_rating,
       t.poster_url,
       t.backdrop_url,
       t.seo_meta,
       t.status,
       t.external_source,
       EXISTS (
         SELECT 1
         FROM movie.episodes e
         JOIN movie.media_assets ma ON ma.episode_id = e.id
         WHERE e.title_id = t.id
           AND e.status = 'published'
           AND ma.status = 'ready'
           AND ma.drm_protected = true
       ) AS drm_protected,
       coalesce(
         (
           SELECT jsonb_agg(
             jsonb_build_object('id', g.id, 'slug', g.slug, 'name', g.name)
             ORDER BY g.name ASC
           )
           FROM movie.title_genres tg
           JOIN movie.genres g ON g.id = tg.genre_id
           WHERE tg.title_id = t.id
         ),
         '[]'::jsonb
       ) AS genres
     FROM movie.titles t
     WHERE t.status = 'published'
     ORDER BY t.updated_at DESC`
  );

  const documents = titlesResult.rows.map((row) => {
    const genres = Array.isArray(row.genres) ? row.genres : [];
    const meta = row.seo_meta && typeof row.seo_meta === 'object' ? row.seo_meta : null;
    const rawRating = meta?.rating ?? meta?.imdbRating ?? meta?.tmdbRating ?? null;
    const numericRating =
      rawRating !== null && rawRating !== undefined && rawRating !== ''
        ? Number(rawRating)
        : NaN;
    const rating =
      Number.isFinite(numericRating) && numericRating > 0
        ? Number(numericRating.toFixed(1))
        : null;
    return {
      id: row.id,
      slug: row.slug,
      type: row.type,
      title: row.title,
      originalTitle: row.original_title ?? null,
      synopsis: row.synopsis ?? null,
      releaseYear: row.release_year ?? null,
      countryCode: row.country_code ?? null,
      countryName: typeof meta?.countryName === 'string' ? meta.countryName : null,
      ageRating: row.age_rating ?? null,
      posterUrl: row.poster_url ?? null,
      backdropUrl: row.backdrop_url ?? null,
      quality: typeof meta?.quality === 'string' ? meta.quality : null,
      lang: typeof meta?.lang === 'string' ? meta.lang : null,
      episodeCurrent: typeof meta?.episodeCurrent === 'string' ? meta.episodeCurrent : null,
      rating,
      drmProtected: Boolean(row.drm_protected),
      status: row.status,
      externalSource: row.external_source ?? null,
      genres,
      genreSlugs: genres.map((g) => g.slug),
    };
  });

  let meilisearchIndexed = 0;
  if (config.meilisearchHost && documents.length > 0) {
    const client = new Meilisearch({
      host: config.meilisearchHost,
      apiKey: config.meilisearchApiKey || undefined,
    });
    const index = client.index('titles');
    const settingsKey = `${config.meilisearchHost}::${JSON.stringify(MEILISEARCH_INDEX_SETTINGS)}`;
    if (appliedMeilisearchSettingsKey !== settingsKey) {
      await index.updateSettings(MEILISEARCH_INDEX_SETTINGS);
      appliedMeilisearchSettingsKey = settingsKey;
    }
    await index.addDocuments(documents, { primaryKey: 'id' });
    meilisearchIndexed = documents.length;
  }

  console.log(
    `Catalog sync complete: ${documents.length} published titles, ${externalIngested} external ingested, ${meilisearchIndexed} indexed to Meilisearch.`
  );

  return {
    syncedTitles: documents.length,
    externalIngested,
    meilisearchIndexed,
  };
}
