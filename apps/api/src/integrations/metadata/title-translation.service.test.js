import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { env } from '../../config/env.js';
import { matchesSearchKeyword, normalizeSearchText } from '../video-provider/provider-utils.js';
import {
  VI_DIACRITIC_RE,
  applyTranslatedTitleToItem,
  cleanRawTitleForTranslation,
  clearTitleTranslationCache,
  detectTitleSourceLanguage,
  flushTitleTranslationCache,
  formatVietnameseTitle,
  isSquashedPinyin,
  localizeCatalogTitles,
  localizeTitleDetail,
  needsVietnameseTitleTranslation,
  recoverAccentedVietnamesePhrase,
  translateProseToVi,
  translateSearchQuery,
} from './title-translation.service.js';

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json' },
  });
}

function googleTranslatePayload(translatedText, detectedSourceLang = 'zh-CN') {
  return [[[translatedText, 'raw', null, null, 10]], null, detectedSourceLang];
}

async function setupIsolatedEnv(t) {
  const originalDataDir = env.dataDir;
  const originalBaseUrl = env.titleTranslateBaseUrl;
  const originalFetch = globalThis.fetch;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'title-translation-test-'));

  env.dataDir = tempDir;
  env.titleTranslateBaseUrl = 'https://translate.test/translate_a/single';
  clearTitleTranslationCache();

  t.after(async () => {
    clearTitleTranslationCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    env.titleTranslateBaseUrl = originalBaseUrl;
    await fs.rm(tempDir, { recursive: true, force: true });
  });

  return { tempDir };
}

test('detectTitleSourceLanguage & needsVietnameseTitleTranslation handle scripts and overrides', () => {
  assert.equal(VI_DIACRITIC_RE.test('Người Nhện'), true);
  assert.equal(VI_DIACRITIC_RE.test('Spider-Man'), false);

  assert.equal(detectTitleSourceLanguage('美国往事'), 'zh-CN');
  assert.equal(needsVietnameseTitleTranslation('美国往事'), true);

  assert.equal(detectTitleSourceLanguage('千と千尋の神隠し'), 'ja');
  assert.equal(detectTitleSourceLanguage('羅生門', { countryCode: 'nhat-ban' }), 'ja');
  assert.equal(detectTitleSourceLanguage('羅生門', { lang: 'Tiếng Nhật' }), 'ja');
  assert.equal(detectTitleSourceLanguage('羅生門', { lang: 'Japanese' }), 'ja');

  assert.equal(
    detectTitleSourceLanguage('进击的巨人', {
      slug: 'bl:12345',
      countryCode: 'nhat-ban',
      lang: 'Tiếng Nhật',
    }),
    'zh-CN'
  );
  assert.equal(
    detectTitleSourceLanguage('名侦探柯南', {
      slug: 'ff:9988',
      countryCode: 'nhat-ban',
    }),
    'zh-CN'
  );
  assert.equal(
    detectTitleSourceLanguage('七人侍', {
      countryCode: 'nhat-ban',
      lang: '国语',
    }),
    'zh-CN'
  );

  assert.equal(detectTitleSourceLanguage('기생충'), 'ko');
  assert.equal(needsVietnameseTitleTranslation('기생충'), true);

  assert.equal(detectTitleSourceLanguage('รักแห่งสยาม'), 'th');
  assert.equal(needsVietnameseTitleTranslation('รักแห่งสยาม'), true);

  assert.equal(detectTitleSourceLanguage('Брат'), 'ru');
  assert.equal(needsVietnameseTitleTranslation('Брат'), true);

  assert.equal(detectTitleSourceLanguage('الرسالة'), 'ar');
  assert.equal(needsVietnameseTitleTranslation('الرسالة'), true);

  assert.equal(detectTitleSourceLanguage('दंगल'), 'hi');
  assert.equal(needsVietnameseTitleTranslation('दंगल'), true);

  assert.equal(detectTitleSourceLanguage('The Dark Knight'), null);
  assert.equal(needsVietnameseTitleTranslation('The Dark Knight'), false);
  assert.equal(detectTitleSourceLanguage('Bố Già (2021)'), null);
  assert.equal(needsVietnameseTitleTranslation('Bố Già (2021)'), false);
  assert.equal(needsVietnameseTitleTranslation('Đại Thoại Tây Du (大话西游)'), false);
  assert.equal(needsVietnameseTitleTranslation(''), false);
  assert.equal(needsVietnameseTitleTranslation(null), false);
});

test('cleanRawTitleForTranslation, formatVietnameseTitle, isSquashedPinyin & applyTranslatedTitleToItem', () => {
  assert.equal(cleanRawTitleForTranslation('  《美国往事》  ', 'zh-CN'), '美国往事');
  assert.equal(cleanRawTitleForTranslation('美国往事国语4K', 'zh-CN'), '美国往事');
  assert.equal(cleanRawTitleForTranslation('功夫4K', 'zh-CN'), '功夫');
  assert.equal(cleanRawTitleForTranslation('影HD', 'zh-CN'), '影HD');
  assert.equal(cleanRawTitleForTranslation('无间道 [HD][国语][中字]', 'zh-CN'), '无间道');
  assert.equal(cleanRawTitleForTranslation('《少林寺》(HD)', 'zh-CN'), '少林寺');
  assert.equal(cleanRawTitleForTranslation('《A》与《B》', 'zh-CN'), '《A》与《B》');
  assert.equal(cleanRawTitleForTranslation('「千と千尋の神隠し」', 'ja'), '千と千尋の神隠し');
  assert.equal(cleanRawTitleForTranslation('『君の名は。』', 'ja'), '君の名は。');

  assert.equal(
    formatVietnameseTitle(
      'người nhện：không còn nhà - phần 2 — hồi kết（bản 4K AI ID HD）',
      '蜘蛛侠'
    ),
    'Người nhện: Không còn nhà - Phần 2 — Hồi kết (Bản 4K AI ID HD)'
  );
  assert.equal(formatVietnameseTitle('《người hùng》，tập 1', '英雄'), 'Người hùng, tập 1');
  assert.equal(formatVietnameseTitle('美国往事', '美国往事'), null);
  assert.equal(formatVietnameseTitle('《美国往事》', '美国往事'), null);
  assert.equal(formatVietnameseTitle('   ', '美国往事'), null);

  assert.equal(isSquashedPinyin('meiguowangshiguoyu4K'), true);
  assert.equal(isSquashedPinyin('tiewanjiaofeiHD'), true);
  assert.equal(isSquashedPinyin('abcd4k'), false);
  assert.equal(isSquashedPinyin('Once Upon a Time'), false);

  const squashedItem = applyTranslatedTitleToItem(
    {
      slug: 'ff:1',
      title: '美国往事国语4K',
      originalTitle: 'meiguowangshi4k',
      alternativeNames: ['Ngày Xưa', 'Ngày Xưa'],
    },
    'Ngày Xưa Ở Mỹ'
  );
  assert.equal(squashedItem.title, 'Ngày Xưa Ở Mỹ');
  assert.equal(squashedItem.originalTitle, '美国往事国语4K');
  assert.deepEqual(squashedItem.alternativeNames, ['Ngày Xưa']);

  const namedItem = applyTranslatedTitleToItem(
    {
      slug: 'k20:1',
      title: '千と千尋の神隠し',
      originalTitle: 'Spirited Away',
      alternativeNames: ['Sen to Chihiro'],
    },
    'Vùng Đất Linh Hồn'
  );
  assert.equal(namedItem.title, 'Vùng Đất Linh Hồn');
  assert.equal(namedItem.originalTitle, '千と千尋の神隠し');
  assert.deepEqual(namedItem.alternativeNames, ['Sen to Chihiro', 'Spirited Away']);
});

test('localizeCatalogTitles separates source languages into distinct sl batches and localizes detail', async (t) => {
  await setupIsolatedEnv(t);
  const requests = [];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    const sl = parsed.searchParams.get('sl');
    const q = parsed.searchParams.get('q');
    requests.push({ sl, q });

    const mapping = {
      'zh-CN': {
        '功夫': 'tuyệt đỉnh kung fu',
        '少林足球': 'đội bóng thiếu lâm',
      },
      ja: {
        '千と千尋の神隠し': 'vùng đất linh hồn',
      },
      ko: {
        '기생충': 'ký sinh trùng',
      },
      ru: {
        'Брат': 'người anh em',
      },
    };

    const lines = q.split('\n').map((line) => mapping[sl]?.[line] || line);
    return jsonResponse(googleTranslatePayload(lines.join('\n'), sl));
  };

  const result = await localizeCatalogTitles([
    { slug: 'ff:1', title: '功夫4K' },
    { slug: 'k20:2', title: '千と千尋の神隠し' },
    { slug: 'ko:3', title: '기생충' },
    { slug: 'ru:4', title: 'Брат' },
    { slug: 'en:5', title: 'Inception' },
    { slug: 'ff:6', title: '少林足球' },
  ]);

  assert.equal(result[0].title, 'Tuyệt đỉnh kung fu');
  assert.equal(result[0].originalTitle, '功夫4K');
  assert.equal(result[1].title, 'Vùng đất linh hồn');
  assert.equal(result[2].title, 'Ký sinh trùng');
  assert.equal(result[3].title, 'Người anh em');
  assert.equal(result[4].title, 'Inception');
  assert.equal(result[5].title, 'Đội bóng thiếu lâm');

  assert.equal(requests.length, 4);
  assert.equal(requests.some((r) => r.sl === 'auto'), false);
  const bySl = Object.fromEntries(requests.map((r) => [r.sl, r.q]));
  assert.equal(bySl['zh-CN'], '功夫\n少林足球');
  assert.equal(bySl.ja, '千と千尋の神隠し');
  assert.equal(bySl.ko, '기생충');
  assert.equal(bySl.ru, 'Брат');

  clearTitleTranslationCache();
  requests.length = 0;

  const detail = await localizeTitleDetail({
    slug: 'ff:1',
    title: '功夫',
    relatedTitles: [{ slug: 'ff:6', title: '少林足球' }, { slug: 'en:5', title: 'Inception' }],
  });
  assert.equal(detail.title, 'Tuyệt đỉnh kung fu');
  assert.equal(detail.relatedTitles[0].title, 'Đội bóng thiếu lâm');
  assert.equal(detail.relatedTitles[1].title, 'Inception');
  assert.equal(requests.length, 1);
  assert.equal(requests[0].q, '功夫\n少林足球');
});

test('localizeCatalogTitles bisects batches recursively on line-count mismatch', async (t) => {
  await setupIsolatedEnv(t);
  const calls = [];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    const q = parsed.searchParams.get('q');
    const items = q.split('\n');
    calls.push(items);

    if (items.length === 4) {
      return jsonResponse(googleTranslatePayload('gộp dòng 1\ngộp dòng 2', 'zh-CN'));
    }
    const dict = {
      '标题一': 'tiêu đề một',
      '标题二': 'tiêu đề hai',
      '标题三': 'tiêu đề ba',
      '标题四': 'tiêu đề bốn',
    };
    return jsonResponse(googleTranslatePayload(items.map((x) => dict[x]).join('\n'), 'zh-CN'));
  };

  const items = [
    { slug: 'ff:1', title: '标题一' },
    { slug: 'ff:2', title: '标题二' },
    { slug: 'ff:3', title: '标题三' },
    { slug: 'ff:4', title: '标题四' },
  ];

  const localized = await localizeCatalogTitles(items);
  assert.deepEqual(
    localized.map((x) => x.title),
    ['Tiêu đề một', 'Tiêu đề hai', 'Tiêu đề ba', 'Tiêu đề bốn']
  );
  assert.equal(calls.length, 3);
});

test('localizeCatalogTitles persists translations to disk and reloads with 0 network calls', async (t) => {
  const { tempDir } = await setupIsolatedEnv(t);
  let networkCalls = 0;

  globalThis.fetch = async () => {
    networkCalls += 1;
    return jsonResponse(googleTranslatePayload('anh hùng', 'zh-CN'));
  };

  const first = await localizeCatalogTitles([{ slug: 'ff:10', title: '英雄' }]);
  assert.equal(first[0].title, 'Anh hùng');
  assert.equal(networkCalls, 1);

  await flushTitleTranslationCache();
  const diskRaw = await fs.readFile(path.join(tempDir, 'title-translations.v1.json'), 'utf8');
  const diskJson = JSON.parse(diskRaw);
  assert.equal(diskJson.entries['zh-CN:英雄'].vi, 'Anh hùng');

  clearTitleTranslationCache();
  globalThis.fetch = async () => {
    throw new Error('Network should not be called after disk reload');
  };

  const reloaded = await localizeCatalogTitles([{ slug: 'ff:10', title: '英雄4K' }]);
  assert.equal(reloaded[0].title, 'Anh hùng');
  assert.equal(reloaded[0].originalTitle, '英雄4K');
});

test('localizeCatalogTitles falls back non-fatally on HTTP 500 and trips HTTP 429 cooldown breaker', async (t) => {
  await setupIsolatedEnv(t);
  let mode = 500;
  let fetchCount = 0;

  globalThis.fetch = async () => {
    fetchCount += 1;
    if (mode === 500) {
      return jsonResponse({ error: 'upstream error' }, 500);
    }
    if (mode === 429) {
      return jsonResponse({ error: 'too many requests' }, 429);
    }
    return jsonResponse(googleTranslatePayload('thành công', 'zh-CN'));
  };

  const res500 = await localizeCatalogTitles([{ slug: 'ff:500', title: '服务器错误' }]);
  assert.equal(res500[0].title, '服务器错误');
  assert.equal(fetchCount, 1);

  mode = 429;
  const res429 = await localizeCatalogTitles([{ slug: 'ff:429', title: '限流测试' }]);
  assert.equal(res429[0].title, '限流测试');
  assert.equal(fetchCount, 2);

  mode = 200;
  const resCooldown = await localizeCatalogTitles([{ slug: 'ff:200', title: '冷却测试' }]);
  assert.equal(resCooldown[0].title, '冷却测试');
  assert.equal(fetchCount, 2);
});

test('translateSearchQuery & recoverAccentedVietnamesePhrase handle VI, EN, unaccented VI, and foreign scripts', async (t) => {
  await setupIsolatedEnv(t);
  const requests = [];

  globalThis.fetch = async (url) => {
    const parsed = new URL(url);
    const sl = parsed.searchParams.get('sl');
    const tl = parsed.searchParams.get('tl');
    const q = parsed.searchParams.get('q');
    requests.push({ sl, tl, q });

    if (q === 'Người Nhện' && sl === 'vi') {
      const map = { 'zh-CN': '蜘蛛侠', ja: 'スパイダーマン', ko: '스파이더맨' };
      return jsonResponse(googleTranslatePayload(map[tl], 'vi'));
    }
    if (q === 'Inception' && sl === 'auto' && tl === 'zh-CN') {
      return jsonResponse(googleTranslatePayload('盗梦空间', 'en'));
    }
    if (q === 'nguoi nhen' && sl === 'auto') {
      return jsonResponse(googleTranslatePayload('蜘蛛侠', 'vi'));
    }
    if (q === '功夫' && sl === 'zh-CN' && tl === 'vi') {
      return jsonResponse(googleTranslatePayload('tuyệt đỉnh kung fu', 'zh-CN'));
    }
    return jsonResponse(googleTranslatePayload(q, sl));
  };

  const viRes = await translateSearchQuery('Người Nhện', ['zh-CN', 'ja', 'ko']);
  assert.equal(viRes.detectedScriptLang, null);
  assert.deepEqual(viRes.byLang, {
    'zh-CN': '蜘蛛侠',
    ja: 'スパイダーマン',
    ko: '스파이더맨',
  });
  assert.deepEqual(viRes.variants, ['Người Nhện', '蜘蛛侠', 'スパイダーマン', '스파이더맨']);

  const enRes = await translateSearchQuery('Inception', ['zh-CN']);
  assert.equal(enRes.byLang['zh-CN'], '盗梦空间');
  assert.deepEqual(enRes.variants, ['Inception', '盗梦空间']);

  const unaccentedRejected = await translateSearchQuery('nguoi nhen', ['zh-CN']);
  assert.deepEqual(unaccentedRejected.byLang, {});
  assert.deepEqual(unaccentedRejected.variants, ['nguoi nhen']);

  const recovered = recoverAccentedVietnamesePhrase('nguoi nhen', [
    'Spider-Man',
    'Người Nhện: Không Còn Nhà',
  ]);
  assert.equal(recovered, 'Người Nhện');
  assert.equal(
    recoverAccentedVietnamesePhrase('spider man', ['Spider Man: Homecoming']),
    null
  );

  const recoveredRes = await translateSearchQuery('nguoi nhen', ['zh-CN'], {
    recoveredAccented: recovered,
  });
  assert.equal(recoveredRes.byLang['zh-CN'], '蜘蛛侠');
  assert.deepEqual(recoveredRes.variants, ['nguoi nhen', 'Người Nhện', '蜘蛛侠']);

  const foreignRes = await translateSearchQuery('功夫', ['vi']);
  assert.equal(foreignRes.detectedScriptLang, 'zh-CN');
  assert.equal(foreignRes.byLang.vi, 'Tuyệt đỉnh kung fu');
  assert.deepEqual(foreignRes.variants, ['功夫', 'Tuyệt đỉnh kung fu']);
});

test('normalizeSearchText and matchesSearchKeyword support single strings and unaccented Vietnamese arrays', () => {
  assert.equal(normalizeSearchText('Đất Rừng Phương Nam (2023)!'), 'dat rung phuong nam 2023');

  assert.equal(matchesSearchKeyword(['Inception', '2010'], ''), true);
  assert.equal(matchesSearchKeyword(['Inception', '2010'], 'inception'), true);
  assert.equal(matchesSearchKeyword(['Inception', '2010'], 'matrix'), false);

  assert.equal(
    matchesSearchKeyword(['Người Nhện: Không Còn Nhà'], 'nguoi nhen'),
    true
  );
  assert.equal(
    matchesSearchKeyword(['Đất Rừng Phương Nam'], ['bo gia', 'phuong dat']),
    true
  );
  assert.equal(
    matchesSearchKeyword(['功夫'], ['tuyet dinh kung fu', '功夫']),
    true
  );
  assert.equal(matchesSearchKeyword(['Phim hay nhất'], 'phim a b'), false);
  assert.equal(matchesSearchKeyword(['Người Nhện'], ['   ']), true);
});

test('Stage 3A: translateProseToVi preserves natural sentence casing, strips HTML, persists separately, and localizeTitleDetail translates synopsis & episodes', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'stage3a-i18n-'));
  const originalDataDir = env.dataDir;
  const originalFetch = globalThis.fetch;
  env.dataDir = tmpDir;
  clearTitleTranslationCache();

  const requests = [];
  globalThis.fetch = async (input) => {
    const url = typeof input === 'string' ? input : input.url;
    if (url.includes('translate.googleapis.com')) {
      const parsed = new URL(url);
      const q = parsed.searchParams.get('q') || '';
      requests.push(q);
      if (q.includes('Hero begins')) {
        return jsonResponse([[['Người hùng bắt đầu hành trình mới qua những vùng đất xa xôi.'], null, 'en']]);
      }
      if (q.includes('Opening Arc')) {
        return jsonResponse([[['Mở đầu hành trình'], null, 'en']]);
      }
      return jsonResponse([[['Bản dịch mẫu'], null, 'auto']]);
    }
    return new Response('not found', { status: 404 });
  };

  try {
    const prose = await translateProseToVi(
      '<p>Hero begins a quiet journey across distant lands.</p> https://spam.example.com',
      'en'
    );
    assert.equal(prose, 'Người hùng bắt đầu hành trình mới qua những vùng đất xa xôi.');
    assert.notEqual(prose, 'Người Hùng Bắt Đầu Hành Trình Mới Qua Những Vùng Đất Xa Xôi.');

    await flushTitleTranslationCache();
    const synopsisDiskFile = path.join(tmpDir, 'detail-synopsis-translations.v1.json');
    const saved = JSON.parse(await fs.readFile(synopsisDiskFile, 'utf8'));
    assert.ok(Object.keys(saved).length >= 1);

    const requestCountBeforeCache = requests.length;
    const cachedProse = await translateProseToVi(
      '<p>Hero begins a quiet journey across distant lands.</p> https://spam.example.com',
      'en'
    );
    assert.equal(cachedProse, prose);
    assert.equal(requests.length, requestCountBeforeCache);

    const alreadyVi = await translateProseToVi(
      'Bộ phim kể về hành trình vượt qua thử thách của gia đình nhỏ.',
      'auto'
    );
    assert.equal(alreadyVi, 'Bộ phim kể về hành trình vượt qua thử thách của gia đình nhỏ.');
    assert.equal(requests.length, requestCountBeforeCache);

    const localizedDetail = await localizeTitleDetail({
      slug: 'pt:demo-1',
      source: 'peertube',
      title: 'Phim Độc Lập',
      synopsis: 'Hero begins a quiet journey across distant lands.',
      episodes: [
        { id: 'ep1', title: '第01集 HD中字', episodeNumber: 1 },
        { id: 'ep2', title: 'Opening Arc', episodeNumber: 2 },
      ],
      seasons: [
        {
          seasonNumber: 1,
          episodes: [
            { id: 'ep1', title: '第01集 HD中字', episodeNumber: 1 },
            { id: 'ep2', title: 'Opening Arc', episodeNumber: 2 },
          ],
        },
      ],
    });
    assert.equal(localizedDetail.synopsis, 'Người hùng bắt đầu hành trình mới qua những vùng đất xa xôi.');
    assert.equal(localizedDetail.episodes[0].title, 'Tập 1');
    assert.equal(localizedDetail.episodes[1].title, 'Mở đầu hành trình');
    assert.equal(localizedDetail.seasons[0].episodes[1].title, 'Mở đầu hành trình');
  } finally {
    clearTitleTranslationCache();
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});
