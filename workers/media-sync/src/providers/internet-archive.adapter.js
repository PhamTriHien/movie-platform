const ARCHIVE_BASE = 'https://archive.org';
const DEFAULT_TIMEOUT_MS = 10000;

function slugifyIdentifier(identifier) {
  return String(identifier || '')
    .trim()
    .toLowerCase()
    .replace(/[^a-z0-9-]+/g, '-')
    .replace(/^-+|-+$/g, '');
}

function parseReleaseYear(rawYear) {
  const parsed = Number.parseInt(String(rawYear ?? ''), 10);
  if (Number.isInteger(parsed) && parsed >= 1888 && parsed <= 2100) {
    return parsed;
  }
  return null;
}

function inferMaxResolution(heightValue) {
  const height = Number.parseInt(String(heightValue ?? ''), 10);
  if (!Number.isInteger(height) || height <= 0) {
    return '720p';
  }
  if (height >= 2160) return '2160p';
  if (height >= 1080) return '1080p';
  if (height >= 720) return '720p';
  return '480p';
}

function selectBestMp4File(files) {
  if (!Array.isArray(files)) {
    return null;
  }
  const mp4Files = files.filter(
    (file) => file && typeof file.name === 'string' && file.name.toLowerCase().endsWith('.mp4')
  );
  if (mp4Files.length === 0) {
    return null;
  }

  mp4Files.sort((a, b) => {
    const heightDiff = (Number(b.height) || 0) - (Number(a.height) || 0);
    if (heightDiff !== 0) {
      return heightDiff;
    }
    return (Number(b.size) || 0) - (Number(a.size) || 0);
  });

  return mp4Files[0];
}

function buildDownloadUrl(identifier, fileName) {
  const encodedId = encodeURIComponent(identifier);
  const encodedPath = String(fileName)
    .split('/')
    .map((segment) => encodeURIComponent(segment))
    .join('/');
  return `${ARCHIVE_BASE}/download/${encodedId}/${encodedPath}`;
}

async function fetchJson(url) {
  const response = await fetch(url, {
    headers: { accept: 'application/json' },
    signal: AbortSignal.timeout(DEFAULT_TIMEOUT_MS),
  });
  if (!response.ok) {
    throw new Error(`Internet Archive returned HTTP ${response.status} for ${url}`);
  }
  return response.json();
}

export async function fetchInternetArchiveTitles({ rows = 5, page = 1 } = {}) {
  const safeRows = Math.max(1, Math.min(25, Number.parseInt(String(rows), 10) || 5));
  const safePage = Math.max(1, Number.parseInt(String(page), 10) || 1);

  const searchUrl =
    `${ARCHIVE_BASE}/advancedsearch.php` +
    `?q=collection:feature_films+AND+mediatype:movies` +
    `&fl[]=identifier&fl[]=title&fl[]=year&fl[]=description` +
    `&rows=${safeRows}&page=${safePage}&output=json`;

  const searchPayload = await fetchJson(searchUrl);
  const docs = Array.isArray(searchPayload?.response?.docs) ? searchPayload.response.docs : [];
  if (docs.length === 0) {
    return [];
  }

  const results = await Promise.all(
    docs.map(async (doc) => {
      const identifier = typeof doc?.identifier === 'string' ? doc.identifier.trim() : '';
      if (!identifier) {
        return null;
      }

      try {
        const metadata = await fetchJson(`${ARCHIVE_BASE}/metadata/${encodeURIComponent(identifier)}`);
        const mp4File = selectBestMp4File(metadata?.files);
        if (!mp4File) {
          return null;
        }

        const title = Array.isArray(doc.title)
          ? String(doc.title[0] || identifier).trim()
          : String(doc.title || identifier).trim();
        const rawDesc = Array.isArray(doc.description) ? doc.description[0] : doc.description;
        const synopsis = typeof rawDesc === 'string' && rawDesc.trim() ? rawDesc.trim() : null;
        const slug = `ia-${slugifyIdentifier(identifier)}`;
        const posterUrl = `${ARCHIVE_BASE}/services/img/${encodeURIComponent(identifier)}`;
        const manifestUrl = buildDownloadUrl(identifier, mp4File.name);
        const durationSeconds = Math.max(0, Math.round(Number.parseFloat(String(mp4File.length || '0')) || 0));

        return {
          slug,
          type: 'movie',
          title,
          originalTitle: title,
          synopsis,
          releaseYear: parseReleaseYear(doc.year),
          countryCode: 'us',
          ageRating: null,
          posterUrl,
          backdropUrl: posterUrl,
          seoMeta: {
            source: 'internet_archive',
            identifier,
          },
          externalSource: 'internet_archive',
          externalId: identifier,
          genres: [{ slug: 'co-dien', name: 'Cổ Điển' }],
          episodes: [
            {
              slug: `${slug}-full`,
              episodeKey: 'full',
              seasonNumber: 1,
              episodeNumber: 1,
              title,
              synopsis,
              durationSeconds,
              stillUrl: posterUrl,
              isFreePreview: true,
              mediaAssets: [
                {
                  providerType: 'external_hls',
                  providerName: 'Internet Archive MP4',
                  providerAssetId: `${identifier}:${mp4File.name}`,
                  manifestUrl,
                  drmProtected: false,
                  drmLicenseUrl: null,
                  drmKeyId: null,
                  maxResolution: inferMaxResolution(mp4File.height),
                  audioLanguage: 'en',
                  headers: {},
                },
              ],
            },
          ],
        };
      } catch {
        return null;
      }
    })
  );

  return results.filter(Boolean);
}
