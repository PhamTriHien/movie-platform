import crypto from 'node:crypto';
import path from 'node:path';
import { HttpError } from '../../common/errors.js';
import { createJsonStore } from '../../common/json-store.js';
import { env } from '../../config/env.js';
import { query } from '../../database/db.js';
import { canonicalTitleSlug } from '../../integrations/video-provider/multi-source.aggregator.js';

export const MAX_STORY_BIBLE_ENTRIES = 100;
const MAX_TERM_LENGTH = 80;
const MAX_NOTE_LENGTH = 200;
const FORBIDDEN_KEYS = new Set(['__proto__', 'constructor', 'prototype']);
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const FALLBACK_PG_CODES = new Set([
  '42P01',
  '42703',
  '3F000',
  '28P01',
  '08000',
  '08003',
  '08006',
]);
const FALLBACK_NET_CODES = new Set(['ECONNREFUSED', 'ENOTFOUND', 'ETIMEDOUT', 'ECONNRESET']);

const storyBibleStore = createJsonStore(
  () => path.join(env.dataDir, 'story-bible-glossary.json'),
  () => ({ version: 1, titles: {} })
);

let dbQueryFn = query;

function isFallbackableDbError(err) {
  const code = typeof err?.code === 'string' ? err.code : '';
  return FALLBACK_PG_CODES.has(code) || FALLBACK_NET_CODES.has(code);
}

function parseDbEntries(raw) {
  if (Array.isArray(raw)) {
    return raw;
  }
  if (typeof raw === 'string') {
    try {
      const parsed = JSON.parse(raw);
      return Array.isArray(parsed) ? parsed : [];
    } catch {
      return [];
    }
  }
  return [];
}

async function queryStoryBibleFromPostgres(slugCandidates, normalizedSlug) {
  for (const slug of slugCandidates) {
    const res = await dbQueryFn(
      `SELECT title_slug, entries, updated_at
       FROM movie.story_bible_glossaries
       WHERE title_slug = $1
       LIMIT 1`,
      [slug]
    );
    const row = res?.rows?.[0];
    if (row) {
      return {
        titleSlug: normalizedSlug,
        entries: sanitizeEntries(parseDbEntries(row.entries), { strict: false }),
        updatedAt: row.updated_at ? new Date(row.updated_at).toISOString() : null,
      };
    }
  }
  return {
    titleSlug: normalizedSlug,
    entries: [],
    updatedAt: null,
  };
}

async function saveStoryBibleToPostgres({ titleSlug, entries, userId, updatedAt }) {
  const cleanUserId =
    typeof userId === 'string' && UUID_RE.test(userId.trim()) ? userId.trim() : null;
  try {
    await dbQueryFn(
      `INSERT INTO movie.story_bible_glossaries (
         title_slug,
         entries,
         updated_by,
         updated_at
       )
       VALUES ($1, $2::jsonb, $3, now())
       ON CONFLICT (title_slug)
       DO UPDATE SET
         entries = EXCLUDED.entries,
         updated_by = EXCLUDED.updated_by,
         updated_at = now()`,
      [titleSlug, JSON.stringify(entries), cleanUserId]
    );
  } catch (err) {
    if (err?.code === '42703') {
      await dbQueryFn(
        `INSERT INTO movie.story_bible_glossaries (
           title_slug,
           entries,
           updated_at
         )
         VALUES ($1, $2::jsonb, now())
         ON CONFLICT (title_slug)
         DO UPDATE SET
           entries = EXCLUDED.entries,
           updated_at = now()`,
        [titleSlug, JSON.stringify(entries)]
      );
    } else {
      throw err;
    }
  }
  return {
    titleSlug,
    entries,
    updatedAt,
  };
}

export function normalizeStoryBibleSlug(rawSlug) {
  const clean = typeof rawSlug === 'string' ? rawSlug.trim().toLowerCase() : '';
  if (
    !clean ||
    clean.length > 200 ||
    /[\u0000-\u001f\u007f\s]/.test(clean) ||
    FORBIDDEN_KEYS.has(clean)
  ) {
    throw new HttpError(400, 'Invalid titleSlug');
  }
  return clean;
}

function sanitizeField(raw, maxLen) {
  return String(raw ?? '')
    .replace(/[\u0000-\u001f\u007f\r\n]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, maxLen);
}

function sanitizeEntries(rawEntries, { strict = false } = {}) {
  if (!Array.isArray(rawEntries)) {
    if (strict) {
      throw new HttpError(400, 'entries must be an array');
    }
    return [];
  }

  const deduped = new Map();
  for (const item of rawEntries) {
    if (!item || typeof item !== 'object' || Array.isArray(item)) {
      if (strict) {
        throw new HttpError(400, 'Each glossary entry must be an object with source and target');
      }
      continue;
    }
    const source = sanitizeField(item.source, MAX_TERM_LENGTH);
    const target = sanitizeField(item.target, MAX_TERM_LENGTH);
    const note = sanitizeField(item.note, MAX_NOTE_LENGTH);

    if (!source || !target || FORBIDDEN_KEYS.has(source)) {
      if (strict) {
        throw new HttpError(400, 'Each glossary entry requires non-empty source and target');
      }
      continue;
    }

    const dedupeKey = source.toLowerCase();
    if (deduped.has(dedupeKey)) {
      deduped.delete(dedupeKey);
    }
    deduped.set(dedupeKey, { source, target, note });
  }

  return Array.from(deduped.values()).slice(0, MAX_STORY_BIBLE_ENTRIES);
}

function resolveSlugCandidates(normalizedSlug) {
  const canonical = canonicalTitleSlug(normalizedSlug);
  if (canonical && canonical !== normalizedSlug && !FORBIDDEN_KEYS.has(canonical)) {
    return [normalizedSlug, canonical];
  }
  return [normalizedSlug];
}

export async function getStoryBibleGlossary(titleSlug) {
  const normalizedSlug = normalizeStoryBibleSlug(titleSlug);
  const slugCandidates = resolveSlugCandidates(normalizedSlug);

  if (env.hasDatabaseUrl) {
    try {
      return await queryStoryBibleFromPostgres(slugCandidates, normalizedSlug);
    } catch (err) {
      if (!isFallbackableDbError(err)) {
        throw err;
      }
    }
  }

  const state = await storyBibleStore.read();
  const titles = state?.titles && typeof state.titles === 'object' ? state.titles : {};

  for (const slug of slugCandidates) {
    if (Object.prototype.hasOwnProperty.call(titles, slug)) {
      const record = titles[slug];
      if (record && typeof record === 'object') {
        return {
          titleSlug: normalizedSlug,
          entries: sanitizeEntries(record.entries, { strict: false }),
          updatedAt: typeof record.updatedAt === 'string' ? record.updatedAt : null,
        };
      }
    }
  }

  return {
    titleSlug: normalizedSlug,
    entries: [],
    updatedAt: null,
  };
}

export async function saveStoryBibleGlossary({ titleSlug, entries, userId = null } = {}) {
  const normalizedSlug = normalizeStoryBibleSlug(titleSlug);
  const cleanEntries = sanitizeEntries(entries, { strict: true });
  const updatedAt = new Date().toISOString();

  if (env.hasDatabaseUrl) {
    try {
      return await saveStoryBibleToPostgres({
        titleSlug: normalizedSlug,
        entries: cleanEntries,
        userId,
        updatedAt,
      });
    } catch (err) {
      if (!isFallbackableDbError(err)) {
        throw err;
      }
    }
  }

  await storyBibleStore.mutate((state) => {
    if (!state.titles || typeof state.titles !== 'object' || Array.isArray(state.titles)) {
      state.titles = {};
    }
    state.titles[normalizedSlug] = {
      titleSlug: normalizedSlug,
      entries: cleanEntries,
      updatedBy: typeof userId === 'string' && userId.trim() ? userId.trim() : null,
      updatedAt,
    };
  });

  return {
    titleSlug: normalizedSlug,
    entries: cleanEntries,
    updatedAt,
  };
}

export async function loadUserStoryBibleGlossary(titleSlug) {
  if (typeof titleSlug !== 'string' || !titleSlug.trim()) {
    return {
      entries: [],
      glossaryMap: {},
      notesMap: {},
      glossaryTerms: [],
      updatedAt: null,
      versionHash: '',
    };
  }
  try {
    const result = await getStoryBibleGlossary(titleSlug);
    const glossaryMap = {};
    const notesMap = {};
    const glossaryTerms = [];
    for (const entry of result.entries) {
      if (!entry.source || !entry.target || FORBIDDEN_KEYS.has(entry.source)) continue;
      glossaryMap[entry.source] = entry.target;
      if (typeof entry.note === 'string' && entry.note.trim()) {
        notesMap[entry.source] = entry.note.trim();
      }
      glossaryTerms.push(entry.source);
    }
    const versionHash =
      result.entries.length > 0
        ? crypto
            .createHash('sha1')
            .update(JSON.stringify(result.entries))
            .digest('hex')
            .slice(0, 10)
        : '';
    return {
      entries: result.entries,
      glossaryMap,
      notesMap,
      glossaryTerms,
      updatedAt: result.updatedAt,
      versionHash,
    };
  } catch {
    return {
      entries: [],
      glossaryMap: {},
      notesMap: {},
      glossaryTerms: [],
      updatedAt: null,
      versionHash: '',
    };
  }
}

export function applyUserGlossaryToStoryBible(storyBible, userGlossary) {
  if (!storyBible || typeof storyBible !== 'object') {
    return storyBible;
  }
  if (!storyBible.glossary || typeof storyBible.glossary !== 'object' || Array.isArray(storyBible.glossary)) {
    storyBible.glossary = {};
  }
  if (
    !storyBible.glossaryNotes ||
    typeof storyBible.glossaryNotes !== 'object' ||
    Array.isArray(storyBible.glossaryNotes)
  ) {
    storyBible.glossaryNotes = {};
  }

  const glossaryMap =
    userGlossary?.glossaryMap && typeof userGlossary.glossaryMap === 'object'
      ? userGlossary.glossaryMap
      : userGlossary && typeof userGlossary === 'object' && !Array.isArray(userGlossary)
        ? userGlossary
        : {};
  const userEntries = Object.entries(glossaryMap).filter(
    ([source, target]) =>
      typeof source === 'string' &&
      source.trim() &&
      typeof target === 'string' &&
      target.trim() &&
      !FORBIDDEN_KEYS.has(source.trim())
  );

  if (userEntries.length === 0) {
    return storyBible;
  }

  const prioritized = {};
  const prioritizedNotes = {};
  const overriddenLower = new Set();
  const incomingNotesMap =
    userGlossary?.notesMap && typeof userGlossary.notesMap === 'object'
      ? userGlossary.notesMap
      : {};
  if (Array.isArray(userGlossary?.entries)) {
    for (const item of userGlossary.entries) {
      const src = typeof item?.source === 'string' ? item.source.trim() : '';
      const note = typeof item?.note === 'string' ? item.note.trim() : '';
      if (src && note && !FORBIDDEN_KEYS.has(src)) {
        prioritizedNotes[src] = note;
      }
    }
  }

  for (const [rawSource, rawTarget] of userEntries) {
    const source = rawSource.trim();
    const target = rawTarget.trim();
    prioritized[source] = target;
    overriddenLower.add(source.toLowerCase());
    if (
      !prioritizedNotes[source] &&
      typeof incomingNotesMap[rawSource] === 'string' &&
      incomingNotesMap[rawSource].trim()
    ) {
      prioritizedNotes[source] = incomingNotesMap[rawSource].trim();
    }
  }

  for (const [existingKey, existingVal] of Object.entries(storyBible.glossary)) {
    if (FORBIDDEN_KEYS.has(existingKey) || overriddenLower.has(existingKey.toLowerCase())) {
      continue;
    }
    prioritized[existingKey] = existingVal;
    if (
      typeof storyBible.glossaryNotes[existingKey] === 'string' &&
      storyBible.glossaryNotes[existingKey].trim()
    ) {
      prioritizedNotes[existingKey] = storyBible.glossaryNotes[existingKey].trim();
    }
  }

  storyBible.glossary = prioritized;
  storyBible.glossaryNotes = prioritizedNotes;
  if (typeof userGlossary?.versionHash === 'string' && userGlossary.versionHash) {
    storyBible._userGlossaryHash = userGlossary.versionHash;
  } else {
    storyBible._userGlossaryHash = crypto
      .createHash('sha1')
      .update(JSON.stringify(userEntries))
      .digest('hex')
      .slice(0, 10);
  }

  return storyBible;
}

export function _setStoryBibleDbQueryForTests(fn) {
  dbQueryFn = typeof fn === 'function' ? fn : query;
}
