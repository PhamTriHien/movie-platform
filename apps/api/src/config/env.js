import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import dotenv from 'dotenv';
import { HttpError } from '../common/errors.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootEnvPath = path.resolve(__dirname, '../../../../.env');

if (fs.existsSync(rootEnvPath)) {
  dotenv.config({ path: rootEnvPath, quiet: true });
}

function parseOrigins(raw) {
  return String(raw || 'http://localhost:3000,http://127.0.0.1:3000')
    .split(',')
    .map((item) => item.trim())
    .filter(Boolean);
}

function parseTrustProxy(raw, nodeEnv) {
  const trimmed = String(raw ?? '').trim();
  if (!trimmed) {
    return nodeEnv === 'production' ? 1 : false;
  }
  const lower = trimmed.toLowerCase();
  if (lower === 'true') return true;
  if (lower === 'false') return false;
  if (/^\d+$/.test(trimmed)) return Number.parseInt(trimmed, 10);
  return trimmed;
}

const nodeEnv = (process.env.NODE_ENV || 'development').trim();
const databaseUrl = (process.env.DATABASE_URL || '').trim();
const configuredDataDir = (process.env.DATA_DIR || '').trim();
const supabaseUrl = (process.env.SUPABASE_URL || '').trim().replace(/\/+$/, '');
const supabasePublishableKey = (process.env.SUPABASE_PUBLISHABLE_KEY || '').trim();
const explicitApiPublicUrl = (process.env.API_PUBLIC_URL || '').trim();
const explicitLlmProvider = (process.env.TRANSLATION_LLM_PROVIDER || '').trim().toLowerCase();
const translationLlmBaseUrl = (process.env.TRANSLATION_LLM_BASE_URL || '')
  .trim()
  .replace(/\/+$/, '');
const translationLlmProvider =
  explicitLlmProvider || (process.env.GEMINI_API_KEY ? 'gemini' : 'openai');
const isLocalLlmProvider =
  translationLlmProvider === 'local' || translationLlmProvider === 'openai-compatible';
const translationLlmApiKey = (
  process.env.TRANSLATION_LLM_API_KEY ||
  (explicitLlmProvider === 'openai'
    ? process.env.OPENAI_API_KEY || ''
    : explicitLlmProvider === 'gemini'
      ? process.env.GEMINI_API_KEY || ''
      : isLocalLlmProvider
        ? ''
        : process.env.GEMINI_API_KEY || process.env.OPENAI_API_KEY || '')
).trim();
const translationLlmModel = (
  process.env.TRANSLATION_LLM_MODEL ||
  (translationLlmProvider === 'gemini' ? 'gemini-2.5-flash-lite' : 'gpt-4o-mini')
).trim();
const rawTtsIdleTimeout = process.env.TTS_WORKER_IDLE_TIMEOUT_MS;
const parsedTtsIdleTimeout =
  rawTtsIdleTimeout === undefined || rawTtsIdleTimeout.trim() === ''
    ? 240000
    : Number(rawTtsIdleTimeout.trim());
const ttsWorkerIdleTimeoutMs = Number.isFinite(parsedTtsIdleTimeout)
  ? parsedTtsIdleTimeout > 0
    ? parsedTtsIdleTimeout
    : 0
  : 240000;

export const env = {
  nodeEnv,
  trustProxy: parseTrustProxy(process.env.TRUST_PROXY, nodeEnv),
  port: Number(process.env.PORT || 4000),
  corsOrigins: parseOrigins(process.env.CORS_ORIGINS),
  databaseUrl,
  hasDatabaseUrl: Boolean(databaseUrl),
  supabaseRestEnabled: Boolean(!databaseUrl && supabaseUrl && supabasePublishableKey),
  phimApiBaseUrl: (process.env.PHIMAPI_BASE_URL || 'https://phimapi.com').trim().replace(/\/+$/, ''),
  nguoncBaseUrl: (process.env.NGUONC_BASE_URL || 'https://phim.nguonc.com').trim().replace(/\/+$/, ''),
  archiveBaseUrl: (process.env.ARCHIVE_BASE_URL || 'https://archive.org').trim().replace(/\/+$/, ''),
  ophimBaseUrl: (process.env.OPHIM_BASE_URL || '').trim().replace(/\/+$/, ''),
  vsmovBaseUrl: (process.env.VSMOV_BASE_URL || 'https://vsmov.com/api').trim().replace(/\/+$/, ''),
  peerTubeSearchBaseUrl: (process.env.PEERTUBE_SEARCH_URL || 'https://sepiasearch.org')
    .trim()
    .replace(/\/+$/, ''),
  dailymotionApiBaseUrl: (process.env.DAILYMOTION_API_URL || 'https://api.dailymotion.com')
    .trim()
    .replace(/\/+$/, ''),
  odyseeSearchBaseUrl: (process.env.ODYSEE_SEARCH_URL || 'https://lighthouse.odysee.tv')
    .trim()
    .replace(/\/+$/, ''),
  odyseeApiBaseUrl: (process.env.ODYSEE_API_URL || 'https://api.na-backend.odysee.com')
    .trim()
    .replace(/\/+$/, ''),
  cnAiBfzyBaseUrl: (process.env.CN_AI_BFZY_BASE_URL ?? 'https://bfzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiLziBaseUrl: (process.env.CN_AI_LZI_BASE_URL ?? 'https://cj.lziapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiModuBaseUrl: (process.env.CN_AI_MODU_BASE_URL ?? 'https://caiji.moduapi.cc/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiMtzyBaseUrl: (process.env.CN_AI_MTZY_BASE_URL ?? 'https://caiji.maotaizy.cc/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiAcfunBaseUrl: (process.env.CN_AI_ACFUN_BASE_URL ?? 'https://www.acfun.cn')
    .trim()
    .replace(/\/+$/, ''),
  cnAiWujinBaseUrl: (process.env.CN_AI_WUJIN_BASE_URL ?? 'https://api.wujinapi.me/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiGuangsuBaseUrl: (process.env.CN_AI_GUANGSU_BASE_URL ?? 'https://api.guangsuapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiJinyingBaseUrl: (process.env.CN_AI_JINYING_BASE_URL ?? 'https://jinyingzy.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiSuboBaseUrl: (process.env.CN_AI_SUBO_BASE_URL ?? 'https://subocaiji.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiBdzyBaseUrl: (process.env.CN_AI_BDZY_BASE_URL ?? 'https://api.apibdzy.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiXinlangBaseUrl: (process.env.CN_AI_XINLANG_BASE_URL ?? 'https://api.xinlangapi.com/xinlangapi.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  cnAiYzzyBaseUrl: (process.env.CN_AI_YZZY_BASE_URL ?? 'https://api.yzzy-api.com/inc/apijson.php')
    .trim()
    .replace(/\/+$/, ''),
  ffzyBaseUrl: (process.env.FFZY_BASE_URL ?? 'https://api.ffzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  ikunBaseUrl: (process.env.IKUN_BASE_URL ?? 'https://ikunzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  suoniBaseUrl: (process.env.SUONI_BASE_URL ?? 'https://suoniapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  zuidBaseUrl: (process.env.ZUID_BASE_URL ?? 'https://api.zuidapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  sdzyBaseUrl: (process.env.SDZY_BASE_URL ?? 'https://sdzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  rycjBaseUrl: (process.env.RYCJ_BASE_URL ?? 'https://cj.rycjapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  niuniuBaseUrl: (process.env.NIUNIU_BASE_URL ?? 'https://api.niuniuzy.me/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  wujinBaseUrl: (process.env.WUJIN_BASE_URL ?? 'https://api.wujinapi.me/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  bfzyBaseUrl: (process.env.BFZY_BASE_URL ?? 'https://bfzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  lziBaseUrl: (process.env.LZI_BASE_URL ?? 'https://cj.lziapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  dyttBaseUrl: (process.env.DYTT_BASE_URL ?? 'https://caiji.dyttzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  moduBaseUrl: (process.env.MODU_BASE_URL ?? 'https://caiji.moduapi.cc/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  yzzyBaseUrl: (process.env.YZZY_BASE_URL ?? 'https://api.yzzy-api.com/inc/apijson.php')
    .trim()
    .replace(/\/+$/, ''),
  hongniuBaseUrl: (process.env.HONGNIU_BASE_URL ?? 'https://www.hongniuzy2.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  hgyxBaseUrl: (process.env.HGYX_BASE_URL ?? 'https://hong.hgyx.vip/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  lovedanBaseUrl: (process.env.LOVEDAN_BASE_URL ?? 'https://lovedan.net/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  wsyzyBaseUrl: (process.env.WSYZY_BASE_URL ?? 'https://api.wsyzy.net/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  kuaicheBaseUrl: (process.env.KUAICHE_BASE_URL ?? 'https://caiji.kuaichezy.org/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  okzyBaseUrl: (process.env.OKZY_BASE_URL ?? 'https://api.okzyw.net/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  yayaBaseUrl: (process.env.YAYA_BASE_URL ?? 'https://cj.yayazy.net/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  xinlangBaseUrl: (process.env.XINLANG_BASE_URL ?? 'https://api.xinlangapi.com/xinlangapi.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  guangsuBaseUrl: (process.env.GUANGSU_BASE_URL ?? 'https://api.guangsuapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  jinyingBaseUrl: (process.env.JINYING_BASE_URL ?? 'https://jyzyapi.com/provide/vod/from/jinyingm3u8')
    .trim()
    .replace(/\/+$/, ''),
  suboBaseUrl: (process.env.SUBO_BASE_URL ?? 'https://subocaiji.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  huohuBaseUrl: (process.env.HUOHU_BASE_URL ?? 'https://hhzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  huyaBaseUrl: (process.env.HUYA_BASE_URL ?? 'https://www.huyaapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  yinghuaBaseUrl: (process.env.YINGHUA_BASE_URL ?? 'https://m3u8.apiyhzy.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  xgzyBaseUrl: (process.env.XGZY_BASE_URL ?? 'https://caiji.xgzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  dzzyBaseUrl: (process.env.DZZY_BASE_URL ?? 'https://cdn.dzzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  tianyaBaseUrl: (process.env.TIANYA_BASE_URL ?? 'https://tyyszyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  ukuBaseUrl: (process.env.UKU_BASE_URL ?? 'https://api.ukuapi88.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  diyiBaseUrl: (process.env.DIYI_BASE_URL ?? 'https://caiji.diyizy.net/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  baiduBaseUrl: (process.env.BAIDU_BASE_URL ?? 'https://api.apibdzy.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  vimeoApiBaseUrl: (process.env.VIMEO_API_URL ?? 'https://vimeo.com/api/v2').trim().replace(/\/+$/, ''),
  nasaApiBaseUrl: (process.env.NASA_API_URL ?? 'https://images-api.nasa.gov').trim().replace(/\/+$/, ''),
  wikimediaApiBaseUrl: (process.env.WIKIMEDIA_API_URL ?? 'https://commons.wikimedia.org/w/api.php').trim().replace(/\/+$/, ''),
  acfunBaseUrl: (process.env.ACFUN_BASE_URL ?? 'https://www.acfun.cn').trim().replace(/\/+$/, ''),
  jisuBaseUrl: (process.env.JISU_BASE_URL ?? 'https://jszyapi.com/api.php/provide/vod').trim().replace(/\/+$/, ''),
  iqiyiBaseUrl: (process.env.IQIYI_BASE_URL ?? 'https://www.iqiyizyapi.com/api.php/provide/vod').trim().replace(/\/+$/, ''),
  bilibiliApiBaseUrl: (process.env.BILIBILI_API_URL ?? 'https://api.bilibili.com').trim().replace(/\/+$/, ''),
  changzhangBaseUrl: (process.env.CHANGZHANG_BASE_URL ?? 'https://api.changzhang.tv/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  jijiBaseUrl: (process.env.JIJI_BASE_URL ?? 'https://caiji.jjzyapi.com/api.php/provide/vod')
    .trim()
    .replace(/\/+$/, ''),
  zy360BaseUrl: (process.env.ZY360_BASE_URL ?? 'https://360zy5.com/api.php/provide/vod').trim().replace(/\/+$/, ''),
  k20AnimeBaseUrl: (process.env.K20_ANIME_BASE_URL ?? 'https://anime.k-20.xyz').trim().replace(/\/+$/, ''),
  youtubeFeedBaseUrl: (process.env.YOUTUBE_FEED_BASE_URL ?? 'https://www.youtube.com/feeds/videos.xml').trim().replace(/\/+$/, ''),
  juliangBaseUrl: (process.env.JULIANG_BASE_URL ?? 'https://api.juliang.live/api/provide/vod').trim().replace(/\/+$/, ''),
  ddzyBaseUrl: (process.env.DDZY_BASE_URL ?? 'https://dd.jzcbed.xyz/api.php/provide/vod').trim().replace(/\/+$/, ''),
  qlysBaseUrl: (process.env.QLYS_BASE_URL ?? 'https://www.qlys.cc/api.php/provide/vod').trim().replace(/\/+$/, ''),
  cinemetaBaseUrl: (process.env.CINEMETA_BASE_URL || 'https://v3-cinemeta.strem.io').trim().replace(/\/+$/, ''),
  wikidataSparqlUrl: (process.env.WIKIDATA_SPARQL_URL || 'https://query.wikidata.org/sparql').trim(),
  titleTranslateBaseUrl: (
    process.env.TITLE_TRANSLATE_BASE_URL ?? 'https://translate.googleapis.com/translate_a/single'
  )
    .trim()
    .replace(/\/+$/, ''),
  imdbRatingsDatasetUrl: (
    process.env.IMDB_RATINGS_DATASET_URL || 'https://datasets.imdbws.com/title.ratings.tsv.gz'
  ).trim(),
  movielensDatasetUrl: (
    process.env.MOVIELENS_DATASET_URL || 'https://files.grouplens.org/datasets/movielens/ml-latest-small.zip'
  ).trim(),
  dataDir: configuredDataDir
    ? path.resolve(configuredDataDir)
    : path.resolve(__dirname, '../../.data'),
  supabaseUrl,
  supabasePublishableKey,
  supabaseJwtAud: (process.env.SUPABASE_JWT_AUD || 'authenticated').trim(),
  redisUrl: (process.env.REDIS_URL || '').trim(),
  meilisearchHost: (process.env.MEILISEARCH_HOST || '').trim().replace(/\/+$/, ''),
  meilisearchApiKey: (process.env.MEILISEARCH_API_KEY || '').trim(),
  playbackSigningSecret: (process.env.PLAYBACK_SIGNING_SECRET || '').trim(),
  apiPublicUrl: (explicitApiPublicUrl || 'http://localhost:4000').replace(/\/+$/, ''),
  hasExplicitApiPublicUrl: Boolean(explicitApiPublicUrl),
  asrPythonBin: (process.env.ASR_PYTHON_BIN || 'python').trim(),
  asrWhisperModel: (process.env.ASR_WHISPER_MODEL || 'auto').trim(),
  asrDevice: (process.env.ASR_DEVICE || 'auto').trim(),
  asrComputeType: (process.env.ASR_COMPUTE_TYPE || 'int8').trim(),
  asrBeamSize: Number(process.env.ASR_BEAM_SIZE || 0),
  asrMaxDurationSeconds: Number(process.env.ASR_MAX_DURATION_SECONDS || 21600),
  ttsNeuralEnabled: (process.env.TTS_NEURAL_ENABLED || 'true').trim().toLowerCase() !== 'false',
  ttsNeuralTimeoutMs: Number(process.env.TTS_NEURAL_TIMEOUT_MS || 18000),
  ttsWorkerIdleTimeoutMs,
  translationLlmProvider,
  translationLlmApiKey,
  translationLlmBaseUrl,
  translationLlmModel,
  vastTagUrl: (process.env.VAST_TAG_URL || '').trim(),
  payos: {
    clientId: (process.env.PAYOS_CLIENT_ID || '').trim(),
    apiKey: (process.env.PAYOS_API_KEY || '').trim(),
    checksumKey: (process.env.PAYOS_CHECKSUM_KEY || '').trim(),
    returnUrl: (process.env.PAYOS_RETURN_URL || 'http://localhost:3000/goi-cuoc?status=success').trim(),
    cancelUrl: (process.env.PAYOS_CANCEL_URL || 'http://localhost:3000/goi-cuoc?status=cancelled').trim(),
  },
  googlePlay: {
    serviceAccountJson: (process.env.GOOGLE_PLAY_SERVICE_ACCOUNT_JSON || '').trim(),
    packageName: (process.env.GOOGLE_PLAY_PACKAGE_NAME || '').trim(),
  },
};

export function requireDatabaseUrl() {
  if (!env.databaseUrl) {
    throw new HttpError(503, 'DATABASE_URL is not configured', 'Service Unavailable');
  }
  return env.databaseUrl;
}

export function requirePlaybackSigningSecret() {
  if (!env.playbackSigningSecret) {
    throw new HttpError(503, 'PLAYBACK_SIGNING_SECRET is not configured', 'Service Unavailable');
  }
  return env.playbackSigningSecret;
}

export function requireSupabaseUrl() {
  if (!env.supabaseUrl) {
    throw new HttpError(503, 'SUPABASE_URL is not configured', 'Service Unavailable');
  }
  return env.supabaseUrl;
}

export function requirePayosConfig() {
  if (!env.payos.clientId || !env.payos.apiKey || !env.payos.checksumKey) {
    throw new HttpError(503, 'PayOS credentials are not configured', 'Service Unavailable');
  }
  return env.payos;
}

export function requireGooglePlayConfig() {
  if (!env.googlePlay.serviceAccountJson || !env.googlePlay.packageName) {
    throw new HttpError(503, 'Google Play billing is not configured', 'Service Unavailable');
  }
  return env.googlePlay;
}
