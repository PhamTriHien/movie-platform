import { Router } from 'express';
import { parseKidsFlag } from '../catalog/catalog.service.js';
import { getSearchSuggestions, searchTitles } from './search.service.js';

export const searchRouter = Router();

const SUGGESTIONS_CACHE_CONTROL = 'public, max-age=30, stale-while-revalidate=120';
const SEARCH_CACHE_CONTROL = 'public, max-age=20, stale-while-revalidate=60';

searchRouter.get('/suggestions', async (req, res) => {
  const q = typeof req.query.q === 'string' ? req.query.q.trim() : '';
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 8;
  const kids = parseKidsFlag(req.query.kids);

  const data = await getSearchSuggestions({ q, limit, kids });
  res.setHeader('Cache-Control', SUGGESTIONS_CACHE_CONTROL);
  res.json(data);
});

searchRouter.get('/', async (req, res) => {
  const q = typeof req.query.q === 'string' ? req.query.q.trim() : '';
  const type = typeof req.query.type === 'string' && req.query.type.trim() ? req.query.type.trim() : undefined;
  const genre = typeof req.query.genre === 'string' && req.query.genre.trim() ? req.query.genre.trim() : undefined;
  const country =
    typeof req.query.country === 'string' && req.query.country.trim() ? req.query.country.trim() : undefined;
  const year =
    req.query.year !== undefined && String(req.query.year).trim() !== ''
      ? Number.parseInt(String(req.query.year), 10)
      : undefined;
  const source = typeof req.query.source === 'string' && req.query.source.trim() ? req.query.source.trim() : undefined;
  const category =
    typeof req.query.category === 'string' && req.query.category.trim()
      ? req.query.category.trim()
      : undefined;
  const sort = typeof req.query.sort === 'string' && req.query.sort.trim() ? req.query.sort.trim() : undefined;
  const page = req.query.page !== undefined ? Number.parseInt(String(req.query.page), 10) : 1;
  const limit = req.query.limit !== undefined ? Number.parseInt(String(req.query.limit), 10) : 20;
  const kids = parseKidsFlag(req.query.kids);

  const data = await searchTitles({ q, type, genre, country, year, source, category, sort, page, limit, kids });
  res.setHeader('Cache-Control', SEARCH_CACHE_CONTROL);
  res.json(data);
});
