import { isAcFunSource } from './acfun.live.js';
import { isBilibiliSource, isBilibiliUgcSource } from './bilibili.live.js';
import { isDailymotionChannelSource } from './dailymotion.live.js';
import { isArchiveCollectionSource } from './internet-archive.live.js';
import { isK20Source } from './k20-anime.live.js';
import { isMacCmsSlug, MACCMS_PROVIDER_KEYS } from './maccms.live.js';
import { isNasaSource } from './nasa.live.js';
import { isOdyseeSource } from './odysee.live.js';
import { isPeerTubeInstanceSource } from './peertube.live.js';
import { deterministicUuid, parseDurationMinutes } from './provider-utils.js';
import { isVimeoSource } from './vimeo.live.js';
import { isWikimediaSource } from './wikimedia.live.js';
import { isYouTubeSource } from './youtube.live.js';

const CJK_FOREIGN_RE = /[\u4e00-\u9fff\u3400-\u4dbf\u3040-\u30ff\uac00-\ud7af]/;
const MACCMS_SOURCE_SET = new Set(MACCMS_PROVIDER_KEYS);

const LANG_EXACT_MAP = new Map([
  ['国语', 'Tiếng Trung'],
  ['普通话', 'Tiếng Trung'],
  ['汉语普通话', 'Tiếng Trung'],
  ['汉语', 'Tiếng Trung'],
  ['中文', 'Tiếng Trung'],
  ['华语', 'Tiếng Trung'],
  ['国配', 'Tiếng Trung'],
  ['中配', 'Tiếng Trung'],
  ['粤语', 'Tiếng Quảng Đông'],
  ['粤配', 'Tiếng Quảng Đông'],
  ['英语', 'Tiếng Anh'],
  ['英文', 'Tiếng Anh'],
  ['日语', 'Tiếng Nhật'],
  ['日文', 'Tiếng Nhật'],
  ['日配', 'Tiếng Nhật'],
  ['韩语', 'Tiếng Hàn'],
  ['韩文', 'Tiếng Hàn'],
  ['韩配', 'Tiếng Hàn'],
  ['朝鲜语', 'Tiếng Hàn'],
  ['中字', 'Phụ đề Trung'],
  ['中文字幕', 'Phụ đề Trung'],
  ['简中', 'Phụ đề Trung'],
  ['繁中', 'Phụ đề Trung'],
  ['中简', 'Phụ đề Trung'],
  ['中繁', 'Phụ đề Trung'],
  ['双语', 'Song ngữ'],
  ['中英双语', 'Song ngữ'],
  ['中英双字', 'Song ngữ'],
  ['双语字幕', 'Song ngữ'],
  ['台语', 'Tiếng Đài Loan'],
  ['闽南语', 'Tiếng Đài Loan'],
  ['泰语', 'Tiếng Thái'],
  ['法语', 'Tiếng Pháp'],
  ['德语', 'Tiếng Đức'],
  ['俄语', 'Tiếng Nga'],
  ['西班牙语', 'Tiếng Tây Ban Nha'],
  ['意大利语', 'Tiếng Ý'],
  ['越南语', 'Tiếng Việt'],
  ['印度语', 'Tiếng Hindi'],
  ['印地语', 'Tiếng Hindi'],
  ['葡萄牙语', 'Tiếng Bồ Đào Nha'],
  ['阿拉伯语', 'Tiếng Ả Rập'],
  ['印尼语', 'Tiếng Indonesia'],
  ['原声', 'Nguyên bản'],
  ['原版', 'Nguyên bản'],
  ['en', 'Tiếng Anh'],
  ['eng', 'Tiếng Anh'],
  ['english', 'Tiếng Anh'],
  ['en-us', 'Tiếng Anh'],
  ['en-gb', 'Tiếng Anh'],
  ['engsub', 'Phụ đề Anh'],
  ['vi', 'Tiếng Việt'],
  ['vie', 'Tiếng Việt'],
  ['vn', 'Tiếng Việt'],
  ['vietnamese', 'Tiếng Việt'],
  ['vi-vn', 'Tiếng Việt'],
  ['zh', 'Tiếng Trung'],
  ['zho', 'Tiếng Trung'],
  ['chi', 'Tiếng Trung'],
  ['zh-cn', 'Tiếng Trung'],
  ['zh-tw', 'Tiếng Trung'],
  ['zh-hk', 'Tiếng Trung'],
  ['zh-hans', 'Tiếng Trung'],
  ['zh-hant', 'Tiếng Trung'],
  ['cmn', 'Tiếng Trung'],
  ['chinese', 'Tiếng Trung'],
  ['mandarin', 'Tiếng Trung'],
  ['yue', 'Tiếng Quảng Đông'],
  ['cantonese', 'Tiếng Quảng Đông'],
  ['ja', 'Tiếng Nhật'],
  ['jp', 'Tiếng Nhật'],
  ['jpn', 'Tiếng Nhật'],
  ['japanese', 'Tiếng Nhật'],
  ['ja-jp', 'Tiếng Nhật'],
  ['ko', 'Tiếng Hàn'],
  ['kr', 'Tiếng Hàn'],
  ['kor', 'Tiếng Hàn'],
  ['korean', 'Tiếng Hàn'],
  ['ko-kr', 'Tiếng Hàn'],
  ['fr', 'Tiếng Pháp'],
  ['fra', 'Tiếng Pháp'],
  ['fre', 'Tiếng Pháp'],
  ['french', 'Tiếng Pháp'],
  ['fr-fr', 'Tiếng Pháp'],
  ['de', 'Tiếng Đức'],
  ['deu', 'Tiếng Đức'],
  ['ger', 'Tiếng Đức'],
  ['german', 'Tiếng Đức'],
  ['de-de', 'Tiếng Đức'],
  ['es', 'Tiếng Tây Ban Nha'],
  ['spa', 'Tiếng Tây Ban Nha'],
  ['spanish', 'Tiếng Tây Ban Nha'],
  ['es-es', 'Tiếng Tây Ban Nha'],
  ['ru', 'Tiếng Nga'],
  ['rus', 'Tiếng Nga'],
  ['russian', 'Tiếng Nga'],
  ['ru-ru', 'Tiếng Nga'],
  ['th', 'Tiếng Thái'],
  ['tha', 'Tiếng Thái'],
  ['thai', 'Tiếng Thái'],
  ['th-th', 'Tiếng Thái'],
  ['it', 'Tiếng Ý'],
  ['ita', 'Tiếng Ý'],
  ['italian', 'Tiếng Ý'],
  ['it-it', 'Tiếng Ý'],
  ['pt', 'Tiếng Bồ Đào Nha'],
  ['por', 'Tiếng Bồ Đào Nha'],
  ['portuguese', 'Tiếng Bồ Đào Nha'],
  ['hi', 'Tiếng Hindi'],
  ['hin', 'Tiếng Hindi'],
  ['hindi', 'Tiếng Hindi'],
  ['ar', 'Tiếng Ả Rập'],
  ['ara', 'Tiếng Ả Rập'],
  ['arabic', 'Tiếng Ả Rập'],
  ['id', 'Tiếng Indonesia'],
  ['ind', 'Tiếng Indonesia'],
  ['indonesian', 'Tiếng Indonesia'],
  ['nl', 'Tiếng Hà Lan'],
  ['nld', 'Tiếng Hà Lan'],
  ['dut', 'Tiếng Hà Lan'],
  ['dutch', 'Tiếng Hà Lan'],
  ['pl', 'Tiếng Ba Lan'],
  ['pol', 'Tiếng Ba Lan'],
  ['polish', 'Tiếng Ba Lan'],
  ['original', 'Nguyên bản'],
  ['orig', 'Nguyên bản'],
  ['unknown', null],
  ['und', null],
  ['unk', null],
  ['none', null],
  ['null', null],
  ['n/a', null],
  ['na', null],
  ['other', null],
  ['未知', null],
  ['内详', null],
  ['暂无', null],
  ['其他', null],
]);

const COMPOSITE_CN_LANG_RULES = [
  [/国语|普通话|汉语|中文|华语/, 'Tiếng Trung'],
  [/粤语/, 'Tiếng Quảng Đông'],
  [/台语|闽南语/, 'Tiếng Đài Loan'],
  [/英语|英文/, 'Tiếng Anh'],
  [/日语|日文/, 'Tiếng Nhật'],
  [/韩语|韩文|朝鲜语/, 'Tiếng Hàn'],
  [/泰语/, 'Tiếng Thái'],
  [/法语/, 'Tiếng Pháp'],
  [/德语/, 'Tiếng Đức'],
  [/俄语/, 'Tiếng Nga'],
  [/西班牙语/, 'Tiếng Tây Ban Nha'],
  [/意大利语/, 'Tiếng Ý'],
  [/越南语/, 'Tiếng Việt'],
  [/双语/, 'Song ngữ'],
  [/中字/, 'Phụ đề Trung'],
];

const CLEAN_VI_LANG_RE =
  /^(?:vietsub|thuyết\s*minh|lồng\s*tiếng|tiếng\s+[\p{L}\s]+|phụ\s*đề(?:\s+[\p{L}\s]+)?|song\s*ngữ|nguyên\s*bản)(?:\s*[+/·&-]\s*(?:vietsub|thuyết\s*minh|lồng\s*tiếng|tiếng\s+[\p{L}\s]+|phụ\s*đề(?:\s+[\p{L}\s]+)?|song\s*ngữ|nguyên\s*bản))*$/iu;

const COUNTRY_EXACT_MAP = new Map([
  ['au-my', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['us', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['usa', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['united states', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['america', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['美国', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['欧美', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['my', { countryCode: 'my', countryName: 'Mỹ' }],
  ['mỹ', { countryCode: 'my', countryName: 'Mỹ' }],
  ['âu mỹ', { countryCode: 'au-my', countryName: 'Âu Mỹ' }],
  ['viet-nam', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['vn', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['vietnam', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['viet nam', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['việt nam', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['越南', { countryCode: 'viet-nam', countryName: 'Việt Nam' }],
  ['trung-quoc', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['cn', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['china', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['prc', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['trung quốc', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['中国大陆', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['中国', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['大陆', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['内地', { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }],
  ['hong-kong', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['hk', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['hong kong', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['hồng kông', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['香港', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['中国香港', { countryCode: 'hong-kong', countryName: 'Hồng Kông' }],
  ['dai-loan', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['tw', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['taiwan', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['đài loan', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['台湾', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['中国台湾', { countryCode: 'dai-loan', countryName: 'Đài Loan' }],
  ['nhat-ban', { countryCode: 'nhat-ban', countryName: 'Nhật Bản' }],
  ['jp', { countryCode: 'nhat-ban', countryName: 'Nhật Bản' }],
  ['japan', { countryCode: 'nhat-ban', countryName: 'Nhật Bản' }],
  ['nhật bản', { countryCode: 'nhat-ban', countryName: 'Nhật Bản' }],
  ['日本', { countryCode: 'nhat-ban', countryName: 'Nhật Bản' }],
  ['han-quoc', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['kr', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['korea', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['south korea', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['hàn quốc', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['韩国', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['南韩', { countryCode: 'han-quoc', countryName: 'Hàn Quốc' }],
  ['anh', { countryCode: 'anh', countryName: 'Anh' }],
  ['uk', { countryCode: 'anh', countryName: 'Anh' }],
  ['gb', { countryCode: 'anh', countryName: 'Anh' }],
  ['united kingdom', { countryCode: 'anh', countryName: 'Anh' }],
  ['england', { countryCode: 'anh', countryName: 'Anh' }],
  ['britain', { countryCode: 'anh', countryName: 'Anh' }],
  ['英国', { countryCode: 'anh', countryName: 'Anh' }],
  ['phap', { countryCode: 'phap', countryName: 'Pháp' }],
  ['fr', { countryCode: 'phap', countryName: 'Pháp' }],
  ['france', { countryCode: 'phap', countryName: 'Pháp' }],
  ['pháp', { countryCode: 'phap', countryName: 'Pháp' }],
  ['法国', { countryCode: 'phap', countryName: 'Pháp' }],
  ['duc', { countryCode: 'duc', countryName: 'Đức' }],
  ['de', { countryCode: 'duc', countryName: 'Đức' }],
  ['germany', { countryCode: 'duc', countryName: 'Đức' }],
  ['đức', { countryCode: 'duc', countryName: 'Đức' }],
  ['德国', { countryCode: 'duc', countryName: 'Đức' }],
  ['nga', { countryCode: 'nga', countryName: 'Nga' }],
  ['ru', { countryCode: 'nga', countryName: 'Nga' }],
  ['russia', { countryCode: 'nga', countryName: 'Nga' }],
  ['ussr', { countryCode: 'nga', countryName: 'Nga' }],
  ['俄罗斯', { countryCode: 'nga', countryName: 'Nga' }],
  ['俄国', { countryCode: 'nga', countryName: 'Nga' }],
  ['苏联', { countryCode: 'nga', countryName: 'Nga' }],
  ['thai-lan', { countryCode: 'thai-lan', countryName: 'Thái Lan' }],
  ['th', { countryCode: 'thai-lan', countryName: 'Thái Lan' }],
  ['thailand', { countryCode: 'thai-lan', countryName: 'Thái Lan' }],
  ['thái lan', { countryCode: 'thai-lan', countryName: 'Thái Lan' }],
  ['泰国', { countryCode: 'thai-lan', countryName: 'Thái Lan' }],
  ['an-do', { countryCode: 'an-do', countryName: 'Ấn Độ' }],
  ['in', { countryCode: 'an-do', countryName: 'Ấn Độ' }],
  ['india', { countryCode: 'an-do', countryName: 'Ấn Độ' }],
  ['ấn độ', { countryCode: 'an-do', countryName: 'Ấn Độ' }],
  ['印度', { countryCode: 'an-do', countryName: 'Ấn Độ' }],
  ['canada', { countryCode: 'canada', countryName: 'Canada' }],
  ['ca', { countryCode: 'canada', countryName: 'Canada' }],
  ['加拿大', { countryCode: 'canada', countryName: 'Canada' }],
  ['uc', { countryCode: 'uc', countryName: 'Úc' }],
  ['au', { countryCode: 'uc', countryName: 'Úc' }],
  ['australia', { countryCode: 'uc', countryName: 'Úc' }],
  ['úc', { countryCode: 'uc', countryName: 'Úc' }],
  ['澳大利亚', { countryCode: 'uc', countryName: 'Úc' }],
  ['澳洲', { countryCode: 'uc', countryName: 'Úc' }],
  ['tay-ban-nha', { countryCode: 'tay-ban-nha', countryName: 'Tây Ban Nha' }],
  ['es', { countryCode: 'tay-ban-nha', countryName: 'Tây Ban Nha' }],
  ['spain', { countryCode: 'tay-ban-nha', countryName: 'Tây Ban Nha' }],
  ['tây ban nha', { countryCode: 'tay-ban-nha', countryName: 'Tây Ban Nha' }],
  ['西班牙', { countryCode: 'tay-ban-nha', countryName: 'Tây Ban Nha' }],
  ['y', { countryCode: 'y', countryName: 'Ý' }],
  ['it', { countryCode: 'y', countryName: 'Ý' }],
  ['italy', { countryCode: 'y', countryName: 'Ý' }],
  ['ý', { countryCode: 'y', countryName: 'Ý' }],
  ['意大利', { countryCode: 'y', countryName: 'Ý' }],
  ['ha-lan', { countryCode: 'ha-lan', countryName: 'Hà Lan' }],
  ['nl', { countryCode: 'ha-lan', countryName: 'Hà Lan' }],
  ['netherlands', { countryCode: 'ha-lan', countryName: 'Hà Lan' }],
  ['hà lan', { countryCode: 'ha-lan', countryName: 'Hà Lan' }],
  ['荷兰', { countryCode: 'ha-lan', countryName: 'Hà Lan' }],
  ['ba-lan', { countryCode: 'ba-lan', countryName: 'Ba Lan' }],
  ['pl', { countryCode: 'ba-lan', countryName: 'Ba Lan' }],
  ['poland', { countryCode: 'ba-lan', countryName: 'Ba Lan' }],
  ['波兰', { countryCode: 'ba-lan', countryName: 'Ba Lan' }],
  ['singapore', { countryCode: 'singapore', countryName: 'Singapore' }],
  ['sg', { countryCode: 'singapore', countryName: 'Singapore' }],
  ['新加坡', { countryCode: 'singapore', countryName: 'Singapore' }],
  ['philippines', { countryCode: 'philippines', countryName: 'Philippines' }],
  ['ph', { countryCode: 'philippines', countryName: 'Philippines' }],
  ['菲律宾', { countryCode: 'philippines', countryName: 'Philippines' }],
  ['indonesia', { countryCode: 'indonesia', countryName: 'Indonesia' }],
  ['id', { countryCode: 'indonesia', countryName: 'Indonesia' }],
  ['印度尼西亚', { countryCode: 'indonesia', countryName: 'Indonesia' }],
  ['印尼', { countryCode: 'indonesia', countryName: 'Indonesia' }],
  ['brazil', { countryCode: 'brazil', countryName: 'Brazil' }],
  ['br', { countryCode: 'brazil', countryName: 'Brazil' }],
  ['巴西', { countryCode: 'brazil', countryName: 'Brazil' }],
  ['mexico', { countryCode: 'mexico', countryName: 'Mexico' }],
  ['mx', { countryCode: 'mexico', countryName: 'Mexico' }],
  ['墨西哥', { countryCode: 'mexico', countryName: 'Mexico' }],
  ['quoc-te', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['quốc tế', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['international', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['其他', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['其它', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['国际', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
  ['未知', { countryCode: 'quoc-te', countryName: 'Quốc tế' }],
]);

const COUNTRY_NAME_BY_CODE = new Map(
  Array.from(COUNTRY_EXACT_MAP.values()).map((entry) => [entry.countryCode, entry.countryName])
);

const EPISODE_NOISE_TAG_RE =
  /(?:[\[【(（]\s*(?:HD中字|中字|蓝光|超清|高清|正片|TC|TS|抢先版?|完整版|BD|DVD|4K|2K|1080P|720P|FHD|HD)\s*[\]】)）]|\b(?:HD中字|TC|TS|DVD|BD|4K|2K|1080P|720P)\b|(?:HD中字|蓝光|超清|高清|正片|抢先版?|完整版))/giu;

function resolveSingleLangToken(token) {
  const clean = typeof token === 'string' ? token.replace(/\s+/g, ' ').trim() : '';
  if (!clean) {
    return null;
  }
  const exact = LANG_EXACT_MAP.get(clean);
  if (exact !== undefined) {
    return exact;
  }
  const lower = clean.toLowerCase();
  if (LANG_EXACT_MAP.has(lower)) {
    return LANG_EXACT_MAP.get(lower);
  }
  const strippedParen = lower.replace(/\s*\([^)]*\)\s*/g, '').trim();
  if (strippedParen && LANG_EXACT_MAP.has(strippedParen)) {
    return LANG_EXACT_MAP.get(strippedParen);
  }
  if (!CJK_FOREIGN_RE.test(clean) && CLEAN_VI_LANG_RE.test(clean)) {
    return clean;
  }
  return undefined;
}

export function normalizeLangLabel(rawLang, sourceKey = null) {
  if (typeof rawLang !== 'string') {
    return null;
  }
  const trimmed = rawLang.replace(/\s+/g, ' ').trim();
  if (!trimmed) {
    return null;
  }

  const direct = resolveSingleLangToken(trimmed);
  if (direct !== undefined) {
    return direct;
  }

  const parts = trimmed
    .split(/[/,|、·&+]+/)
    .map((part) => part.trim())
    .filter(Boolean);
  if (parts.length > 1) {
    const mapped = [];
    const seen = new Set();
    for (const part of parts) {
      const normalized = normalizeLangLabel(part, sourceKey);
      if (normalized && !seen.has(normalized)) {
        seen.add(normalized);
        mapped.push(normalized);
      }
    }
    if (mapped.length > 0) {
      return mapped.join(' · ');
    }
  }

  if (CJK_FOREIGN_RE.test(trimmed)) {
    const matched = [];
    const seen = new Set();
    for (const [pattern, label] of COMPOSITE_CN_LANG_RULES) {
      if (pattern.test(trimmed) && !seen.has(label)) {
        seen.add(label);
        matched.push(label);
      }
    }
    if (matched.length > 0) {
      return matched.join(' · ');
    }
    const cleanSource = String(sourceKey || '').trim().toLowerCase();
    if (cleanSource.includes('anime_jp') || /[\u3040-\u30ff]/.test(trimmed)) {
      return 'Tiếng Nhật';
    }
    if (/[\uac00-\ud7af]/.test(trimmed)) {
      return 'Tiếng Hàn';
    }
    return 'Tiếng Trung';
  }

  return CLEAN_VI_LANG_RE.test(trimmed) ? trimmed : null;
}

function cleanEpisodeTotalValue(episodeTotal) {
  if (episodeTotal === null || episodeTotal === undefined) {
    return null;
  }
  const raw = String(episodeTotal).trim();
  if (!raw || /^(?:\?|0+|n\/a|unknown|đang\s+cập\s+nhật|未知|暂无)$/i.test(raw)) {
    return null;
  }
  const cnMatch = raw.match(/(\d+)/);
  if (cnMatch && /集|话|期|tập/i.test(raw)) {
    const n = Number.parseInt(cnMatch[1], 10);
    return Number.isInteger(n) && n > 0 ? String(n) : null;
  }
  if (/^\d+$/.test(raw)) {
    const n = Number.parseInt(raw, 10);
    return Number.isInteger(n) && n > 0 ? String(n) : null;
  }
  return CJK_FOREIGN_RE.test(raw) ? null : raw;
}

export function normalizeEpisodeProgress({
  type,
  episodeCurrent,
  episodeTotal,
  episodeCount,
} = {}) {
  let cleanTotal = cleanEpisodeTotalValue(episodeTotal);
  const rawCurrent = typeof episodeCurrent === 'string' ? episodeCurrent.replace(/\s+/g, ' ').trim() : '';
  let cleanCurrent = rawCurrent || null;

  if (cleanCurrent) {
    const updateMatch = cleanCurrent.match(
      /(?:更新至|连载至|已更新至?)\s*第?\s*0*(\d+)\s*[集话期章回]?/iu
    );
    const fullCountMatch = cleanCurrent.match(/^全\s*0*(\d+)\s*[集话期章回]$/iu);
    const countFullMatch = cleanCurrent.match(/^0*(\d+)\s*[集话期]\s*(?:全|已?完结)$/iu);
    const completedMatch = /^(?:已?完结|全集|全\s*集)$/iu.test(cleanCurrent);
    const epCjkMatch = cleanCurrent.match(
      /^第\s*0*(\d+)\s*[集话期章回](?:\s*(?:HD中字|中字|蓝光|超清|高清|正片|TC|TS|抢先版?|DVD|BD|4K|1080P|720P|HD))?$/iu
    );
    const fullQualityOnly =
      /^(?:(?:HD中字|中字|蓝光|超清|高清|正片|TC|TS|抢先版?|DVD|BD|4K|2K|1080P|720P|FHD|HD|SD|FULL|完整版|国语|粤语|双语)[\s/+|·_-]*)+$/iu.test(
        cleanCurrent
      );

    if (updateMatch) {
      const epNum = Number.parseInt(updateMatch[1], 10);
      cleanCurrent = epNum > 0 ? `Tập ${epNum}` : 'Đang cập nhật';
    } else if (fullCountMatch || countFullMatch) {
      const n = Number.parseInt((fullCountMatch || countFullMatch)[1], 10);
      if (n > 0) {
        cleanCurrent = `Hoàn tất (${n}/${n})`;
        if (!cleanTotal) {
          cleanTotal = String(n);
        }
      } else {
        cleanCurrent = 'Hoàn tất';
      }
    } else if (completedMatch) {
      cleanCurrent = 'Hoàn tất';
    } else if (epCjkMatch) {
      const epNum = Number.parseInt(epCjkMatch[1], 10);
      cleanCurrent = epNum > 0 ? `Tập ${epNum}` : 'Tập 1';
    } else if (fullQualityOnly) {
      cleanCurrent = 'Full';
    } else if (/^Tập\s+0*(\d+)$/i.test(cleanCurrent)) {
      const epNum = Number.parseInt(cleanCurrent.match(/^Tập\s+0*(\d+)$/i)[1], 10);
      cleanCurrent = epNum > 0 ? `Tập ${epNum}` : cleanCurrent;
    } else if (/^(?:预告|先导|预告片)$/iu.test(cleanCurrent)) {
      cleanCurrent = 'Sắp chiếu';
    } else if (CJK_FOREIGN_RE.test(cleanCurrent)) {
      const anyEp = cleanCurrent.match(/(\d+)\s*[集话期]/u);
      if (anyEp) {
        const epNum = Number.parseInt(anyEp[1], 10);
        cleanCurrent = epNum > 0 ? `Tập ${epNum}` : 'Đang cập nhật';
      } else if (/完结/.test(cleanCurrent)) {
        cleanCurrent = 'Hoàn tất';
      } else {
        cleanCurrent = type === 'movie' ? 'Full' : 'Đang cập nhật';
      }
    }
  }

  const isSingleMovie =
    type === 'movie' &&
    (episodeCount === 1 || cleanTotal === '1' || episodeTotal === 1 || episodeTotal === '1');
  if (isSingleMovie && cleanCurrent && /^full$/i.test(cleanCurrent)) {
    cleanTotal = null;
  } else if (cleanCurrent && /^full$/i.test(cleanCurrent) && cleanTotal === '1') {
    cleanTotal = null;
  }

  return {
    episodeCurrent: cleanCurrent,
    episodeTotal: cleanTotal,
  };
}

function lookupCountryCandidate(rawValue) {
  if (typeof rawValue !== 'string') {
    return null;
  }
  const trimmed = rawValue.replace(/\s+/g, ' ').trim();
  if (!trimmed) {
    return null;
  }
  const exact = COUNTRY_EXACT_MAP.get(trimmed) || COUNTRY_EXACT_MAP.get(trimmed.toLowerCase());
  if (exact) {
    return exact;
  }
  if (trimmed.includes(',') || trimmed.includes('/')) {
    const first = trimmed.split(/[,/]+/)[0].trim();
    if (first) {
      return COUNTRY_EXACT_MAP.get(first) || COUNTRY_EXACT_MAP.get(first.toLowerCase()) || null;
    }
  }
  return null;
}

export function normalizeCountry({ countryCode, countryName, sourceKey } = {}) {
  const fromName = lookupCountryCandidate(countryName);
  const fromCode = lookupCountryCandidate(countryCode);

  if (fromCode && fromCode.countryCode !== 'quoc-te') {
    if (
      fromName &&
      fromName.countryCode === fromCode.countryCode &&
      !CJK_FOREIGN_RE.test(fromName.countryName)
    ) {
      return { ...fromName };
    }
    return { ...fromCode };
  }

  if (fromName) {
    return { ...fromName };
  }

  if (fromCode) {
    return { ...fromCode };
  }

  const cleanCode = typeof countryCode === 'string' ? countryCode.trim().toLowerCase() : '';
  const cleanName = typeof countryName === 'string' ? countryName.trim() : '';

  if (
    cleanCode &&
    cleanCode.length > 2 &&
    !CJK_FOREIGN_RE.test(cleanCode) &&
    COUNTRY_NAME_BY_CODE.has(cleanCode)
  ) {
    return {
      countryCode: cleanCode,
      countryName: COUNTRY_NAME_BY_CODE.get(cleanCode),
    };
  }

  if (
    cleanCode &&
    cleanCode.length > 2 &&
    /^[a-z0-9-]+$/.test(cleanCode) &&
    cleanName &&
    cleanName.length > 2 &&
    !CJK_FOREIGN_RE.test(cleanName)
  ) {
    return { countryCode: cleanCode, countryName: cleanName };
  }

  const cleanSource = typeof sourceKey === 'string' ? sourceKey.trim().toLowerCase() : '';
  if (cleanSource.includes('anime_jp')) {
    return { countryCode: 'nhat-ban', countryName: 'Nhật Bản' };
  }
  if (isK20Source(cleanSource)) {
    return cleanSource === 'k20_hh3d'
      ? { countryCode: 'trung-quoc', countryName: 'Trung Quốc' }
      : { countryCode: 'nhat-ban', countryName: 'Nhật Bản' };
  }
  if (isNasaSource(cleanSource)) {
    return { countryCode: 'au-my', countryName: 'Âu Mỹ' };
  }
  if (isAcFunSource(cleanSource)) {
    return { countryCode: 'trung-quoc', countryName: 'Trung Quốc' };
  }

  return { countryCode: 'quoc-te', countryName: 'Quốc tế' };
}

export function normalizeQualityLabel(quality, height) {
  const raw = typeof quality === 'string' ? quality.trim() : '';
  if (raw) {
    if (/4k|2160/i.test(raw)) return '4K';
    if (/1080|fhd|full\s*hd|超清|蓝光/i.test(raw)) return 'FHD';
    if (/720|^hd$|hd\s*ready|web-?dl|bluray|bdrip|hdrip|remux|高清/i.test(raw)) return 'HD';
    if (/480|360|240|^sd$|cam|ts|tc|dvd|标清|抢先/i.test(raw)) return 'SD';
  }

  const h = Number(height);
  if (Number.isFinite(h) && h > 0) {
    if (h >= 2160) return '4K';
    if (h >= 1080) return 'FHD';
    if (h >= 720) return 'HD';
    return 'SD';
  }

  return null;
}

export function formatConciseDurationText(seconds) {
  if (seconds === null || seconds === undefined || seconds === '' || typeof seconds === 'boolean') {
    return null;
  }
  const num = Number(seconds);
  if (!Number.isFinite(num) || num <= 0) {
    return null;
  }
  const totalMinutes = Math.max(1, Math.round(num / 60));
  if (totalMinutes < 60) {
    return `${totalMinutes}m`;
  }
  const hours = Math.floor(totalMinutes / 60);
  const mins = totalMinutes % 60;
  return mins > 0 ? `${hours}h${mins}m` : `${hours}h`;
}

export function derivePosterAspect(item) {
  const source = String(item?.source || '').trim().toLowerCase();
  const slug = String(item?.slug || '').trim().toLowerCase();

  if (slug.startsWith('ai:cn~')) {
    return 'portrait';
  }
  if (
    source === 'ai' ||
    slug.startsWith('ai:') ||
    source === 'youtube' ||
    isYouTubeSource(source) ||
    slug.startsWith('yt:') ||
    source === 'peertube' ||
    isPeerTubeInstanceSource(source) ||
    slug.startsWith('pt:') ||
    source === 'dailymotion' ||
    isDailymotionChannelSource(source) ||
    slug.startsWith('dm:') ||
    source === 'vimeo' ||
    isVimeoSource(source) ||
    slug.startsWith('vm:') ||
    source === 'odysee' ||
    isOdyseeSource(source) ||
    slug.startsWith('od:') ||
    source === 'nasa' ||
    isNasaSource(source) ||
    slug.startsWith('ns:') ||
    source === 'wikimedia' ||
    isWikimediaSource(source) ||
    slug.startsWith('wm:') ||
    source === 'acfun' ||
    isAcFunSource(source) ||
    slug.startsWith('ac:') ||
    source === 'archive' ||
    isArchiveCollectionSource(source) ||
    slug.startsWith('ia:') ||
    slug.startsWith('bl:bv~') ||
    isBilibiliUgcSource(source)
  ) {
    return 'landscape';
  }

  if (
    source === 'phimapi' ||
    source === 'nguonc' ||
    source === 'vsmov' ||
    source === 'ophim' ||
    slug.startsWith('nc:') ||
    slug.startsWith('vs:') ||
    MACCMS_SOURCE_SET.has(source) ||
    isMacCmsSlug(slug) ||
    isK20Source(source) ||
    slug.startsWith('k20:') ||
    isBilibiliSource(source) ||
    slug.startsWith('bl:')
  ) {
    return 'portrait';
  }

  return 'portrait';
}

export function derivePlaybackMode(item) {
  const source = String(item?.source || '').trim().toLowerCase();
  const slug = String(item?.slug || '').trim().toLowerCase();

  if (
    source === 'youtube' ||
    isYouTubeSource(source) ||
    slug.startsWith('yt:') ||
    source === 'dailymotion' ||
    isDailymotionChannelSource(source) ||
    slug.startsWith('dm:') ||
    source === 'vimeo' ||
    isVimeoSource(source) ||
    slug.startsWith('vm:') ||
    slug.startsWith('ai:dm~')
  ) {
    return 'embed';
  }

  if (
    isBilibiliSource(source) ||
    slug.startsWith('bl:') ||
    source === 'odysee' ||
    isOdyseeSource(source) ||
    slug.startsWith('od:') ||
    source === 'peertube' ||
    isPeerTubeInstanceSource(source) ||
    slug.startsWith('pt:') ||
    MACCMS_SOURCE_SET.has(source) ||
    isMacCmsSlug(slug) ||
    source === 'nguonc' ||
    slug.startsWith('nc:') ||
    source === 'vsmov' ||
    slug.startsWith('vs:') ||
    source === 'ai' ||
    slug.startsWith('ai:')
  ) {
    return 'hybrid';
  }

  if (
    source === 'phimapi' ||
    source === 'ophim' ||
    source === 'archive' ||
    isArchiveCollectionSource(source) ||
    slug.startsWith('ia:') ||
    source === 'acfun' ||
    isAcFunSource(source) ||
    slug.startsWith('ac:') ||
    source === 'nasa' ||
    isNasaSource(source) ||
    slug.startsWith('ns:') ||
    source === 'wikimedia' ||
    isWikimediaSource(source) ||
    slug.startsWith('wm:') ||
    isK20Source(source) ||
    slug.startsWith('k20:')
  ) {
    return 'native';
  }

  return 'native';
}

export function cleanEpisodeTitle(
  rawTitle,
  epNumber,
  { title = null, originalTitle = null, isSingleMovie = false } = {}
) {
  const fallbackNumber = Number.isInteger(epNumber) && epNumber > 0 ? epNumber : 1;
  const fallback = isSingleMovie ? 'Full' : `Tập ${fallbackNumber}`;
  if (typeof rawTitle !== 'string') {
    return fallback;
  }

  let cleaned = rawTitle.replace(/\s+/g, ' ').trim();
  if (!cleaned) {
    return fallback;
  }

  if (
    isSingleMovie &&
    ((title && cleaned === String(title).trim()) ||
      (originalTitle && cleaned === String(originalTitle).trim()))
  ) {
    return cleaned;
  }

  cleaned = cleaned
    .replace(EPISODE_NOISE_TAG_RE, ' ')
    .replace(/^[\[【(（]\s*[\]】)）]$/g, '')
    .replace(/第\s*0*(\d+)\s*[集话期章回]/giu, (_, num) => `Tập ${Number.parseInt(num, 10)}`)
    .replace(/\b(?:EP\.?|Episode)\s*0*(\d+)\b/gi, (_, num) => `Tập ${Number.parseInt(num, 10)}`)
    .replace(/\s+/g, ' ')
    .replace(/^[\s:|\-–—·/]+|[\s:|\-–—·/]+$/g, '')
    .trim();

  if (!cleaned || /^full$/i.test(cleaned)) {
    return isSingleMovie ? 'Full' : cleaned ? 'Full' : fallback;
  }

  if (/^0*(\d+)$/.test(cleaned)) {
    const parsedNum = Number.parseInt(cleaned, 10);
    return parsedNum > 0 ? `Tập ${parsedNum}` : fallback;
  }

  if (/^tập\s+0*(\d+)$/i.test(cleaned)) {
    const parsedNum = Number.parseInt(cleaned.match(/^tập\s+0*(\d+)$/i)[1], 10);
    return parsedNum > 0 ? `Tập ${parsedNum}` : fallback;
  }

  cleaned = cleaned.replace(
    /^(Tập\s+0*(\d+))\s*(?:[:|\-–—·/]+\s*Tập\s+0*\2\b)+/i,
    (_, _full, num) => `Tập ${Number.parseInt(num, 10)}`
  );
  cleaned = cleaned.replace(/^Tập\s+0*(\d+)\b/i, (_, num) => `Tập ${Number.parseInt(num, 10)}`);
  cleaned = cleaned.replace(/\s*[:\-–—·]\s*(?=$)/g, '').trim();

  if (!cleaned) {
    return fallback;
  }

  if (/^(Tập\s+\d+)\s*[-–—·]\s*(.+)$/i.test(cleaned)) {
    cleaned = cleaned.replace(/^(Tập\s+\d+)\s*[-–—·]\s*(.+)$/i, '$1: $2');
  } else if (/^(Tập\s+\d+)\s+([^\p{P}\s].*)$/iu.test(cleaned)) {
    cleaned = cleaned.replace(/^(Tập\s+\d+)\s+(.+)$/i, '$1: $2');
  }

  return cleaned;
}

function resolveNormalizedDurationText(item) {
  if (typeof item?.durationSeconds === 'number' && item.durationSeconds > 0) {
    return formatConciseDurationText(item.durationSeconds);
  }
  if (typeof item?.durationMinutes === 'number' && item.durationMinutes > 0) {
    return formatConciseDurationText(item.durationMinutes * 60);
  }
  if (typeof item?.durationText === 'string' && item.durationText.trim()) {
    const raw = item.durationText.trim();
    if (/^(?:0{1,2}:0{2}(?::0{2})?|0+\s*(?:phút|m|min|s)|\?|n\/a)$/i.test(raw)) {
      return null;
    }
    const mins = parseDurationMinutes(raw);
    if (mins && mins > 0) {
      return formatConciseDurationText(mins * 60);
    }
    return null;
  }
  return null;
}

export function normalizeTitleSummary(item, { episodeCount } = {}) {
  if (!item || typeof item !== 'object') {
    return item;
  }

  const sourceKey = item.source || null;
  const { countryCode, countryName } = normalizeCountry({
    countryCode: item.countryCode,
    countryName: item.countryName,
    sourceKey,
  });
  const lang = normalizeLangLabel(item.lang, sourceKey);
  const quality = normalizeQualityLabel(item.quality, item.height);
  const durationText = resolveNormalizedDurationText(item);
  const posterAspect = derivePosterAspect(item);
  const playbackMode = derivePlaybackMode(item);

  const progress = normalizeEpisodeProgress({
    type: item.type,
    episodeCurrent: item.episodeCurrent,
    episodeTotal: item.episodeTotal,
    episodeCount: episodeCount ?? item.episodeCount,
  });

  const normalized = {
    ...item,
    countryCode,
    countryName,
    lang,
    quality,
    durationText,
    episodeCurrent: progress.episodeCurrent,
    posterAspect,
    playbackMode,
  };

  if (Object.hasOwn(item, 'episodeTotal')) {
    normalized.episodeTotal = progress.episodeTotal;
  }

  return normalized;
}

function resolveEpisodeStreamInfo(ep, liveEp, fallbackPlaybackMode) {
  let streamType = typeof ep?.streamType === 'string' && ep.streamType.trim() ? ep.streamType.trim() : null;

  if (!streamType && liveEp) {
    if (typeof liveEp.streamType === 'string' && liveEp.streamType.trim()) {
      streamType = liveEp.streamType.trim();
    } else if (Array.isArray(liveEp.sources) && liveEp.sources.length > 0) {
      const def = liveEp.sources.find((s) => s?.isDefault) || liveEp.sources[0];
      streamType = def?.streamType || null;
    } else if (typeof liveEp.hlsUrl === 'string' && liveEp.hlsUrl.trim()) {
      streamType = 'hls';
    } else if (typeof liveEp.mp4Url === 'string' && liveEp.mp4Url.trim()) {
      streamType = 'mp4';
    } else if (typeof liveEp.embedUrl === 'string' && liveEp.embedUrl.trim()) {
      streamType = 'embed';
    }
  }

  if (!streamType) {
    streamType = fallbackPlaybackMode === 'embed' ? 'embed' : 'hls';
  }

  let supportsDownload = false;
  if (fallbackPlaybackMode === 'embed') {
    supportsDownload = false;
  } else if (liveEp) {
    const hasLazyResolver = typeof liveEp.resolveLiveStream === 'function';
    const hasDownloadableSource =
      (Array.isArray(liveEp.sources) &&
        liveEp.sources.some(
          (src) =>
            src &&
            (src.streamType === 'hls' || src.streamType === 'mp4' || src.streamType === 'dash') &&
            typeof src.manifestUrl === 'string' &&
            src.manifestUrl.trim()
        )) ||
      (typeof liveEp.hlsUrl === 'string' && Boolean(liveEp.hlsUrl.trim())) ||
      (typeof liveEp.mp4Url === 'string' && Boolean(liveEp.mp4Url.trim())) ||
      (typeof liveEp.manifestUrl === 'string' &&
        Boolean(liveEp.manifestUrl.trim()) &&
        liveEp.streamType !== 'embed');
    supportsDownload = Boolean(hasLazyResolver || hasDownloadableSource);
  } else {
    supportsDownload = streamType !== 'embed';
  }

  return { streamType, supportsDownload };
}

export function normalizeTitleDetail(detail, { resolveEpisode = null } = {}) {
  if (!detail || typeof detail !== 'object') {
    return detail;
  }

  const rawEpisodes = Array.isArray(detail.episodes) ? detail.episodes : [];
  const summaryNormalized = normalizeTitleSummary(detail, {
    episodeCount: rawEpisodes.length,
  });

  const isSingleMovie = summaryNormalized.type === 'movie' && rawEpisodes.length <= 1;
  const fallbackPlaybackMode = summaryNormalized.playbackMode;

  const normalizeEpisodeEntry = (ep) => {
    if (!ep || typeof ep !== 'object') {
      return ep;
    }
    const liveEp = typeof resolveEpisode === 'function' ? resolveEpisode(ep.id) : null;
    const { streamType, supportsDownload } = resolveEpisodeStreamInfo(
      ep,
      liveEp,
      fallbackPlaybackMode
    );
    const durationSeconds =
      Number.isFinite(Number(ep.durationSeconds)) && Number(ep.durationSeconds) > 0
        ? Math.round(Number(ep.durationSeconds))
        : 0;

    return {
      ...ep,
      title: cleanEpisodeTitle(ep.title, ep.episodeNumber, {
        title: summaryNormalized.title,
        originalTitle: summaryNormalized.originalTitle,
        isSingleMovie,
      }),
      durationSeconds,
      durationText: formatConciseDurationText(durationSeconds),
      streamType,
      supportsDownload,
    };
  };

  const normalizedEpisodes = rawEpisodes.map(normalizeEpisodeEntry);
  const epById = new Map(normalizedEpisodes.map((ep) => [ep.id, ep]));

  const normalizedSeasons = Array.isArray(detail.seasons)
    ? detail.seasons.map((season) => {
        if (!season || typeof season !== 'object') {
          return season;
        }
        const seasonEps = Array.isArray(season.episodes)
          ? season.episodes.map((ep) => (ep?.id && epById.get(ep.id)) || normalizeEpisodeEntry(ep))
          : [];
        return {
          ...season,
          episodes: seasonEps,
        };
      })
    : [];

  const seenCountries = new Set();
  const normalizedCountries = [];
  for (const entry of Array.isArray(detail.countries) ? detail.countries : []) {
    const mapped = normalizeCountry({
      countryCode: entry?.slug,
      countryName: entry?.name,
      sourceKey: detail.source,
    });
    if (!seenCountries.has(mapped.countryCode)) {
      seenCountries.add(mapped.countryCode);
      normalizedCountries.push({
        id: deterministicUuid(`country:${mapped.countryCode}`),
        slug: mapped.countryCode,
        name: mapped.countryName,
      });
    }
  }
  if (normalizedCountries.length === 0 && summaryNormalized.countryCode) {
    normalizedCountries.push({
      id: deterministicUuid(`country:${summaryNormalized.countryCode}`),
      slug: summaryNormalized.countryCode,
      name: summaryNormalized.countryName || summaryNormalized.countryCode,
    });
  }

  const normalizedRelated = Array.isArray(detail.relatedTitles)
    ? detail.relatedTitles.map((item) => normalizeTitleSummary(item))
    : [];

  const supportsDownload = normalizedEpisodes.some((ep) => Boolean(ep?.supportsDownload));

  const nextSeoMeta =
    detail.seoMeta && typeof detail.seoMeta === 'object'
      ? {
          ...detail.seoMeta,
          quality: summaryNormalized.quality,
          lang: summaryNormalized.lang,
          episodeCurrent: summaryNormalized.episodeCurrent,
          durationText: summaryNormalized.durationText,
        }
      : detail.seoMeta;

  return {
    ...summaryNormalized,
    countries: normalizedCountries,
    supportsDownload,
    relatedTitles: normalizedRelated,
    seoMeta: nextSeoMeta,
    seasons: normalizedSeasons,
    episodes: normalizedEpisodes,
  };
}

export function formatReadableSlugFallback(titleSlug) {
  const clean = typeof titleSlug === 'string' ? titleSlug.trim() : '';
  if (!clean) return 'Phim đã xem';
  const stripped = clean
    .replace(/^[a-z0-9]+:(?:[a-z0-9]+~)*/i, '')
    .replace(/[-_]+/g, ' ')
    .trim();
  if (!stripped || /^\d+$/.test(stripped)) {
    return 'Phim đã xem';
  }
  return stripped.replace(/(^|\s)(\p{L})/gu, (_, space, ch) => `${space}${ch.toLocaleUpperCase('vi')}`);
}

export function normalizeProgressEpisodeTitle(rawEpisodeTitle, episodeSlug = '', title = '') {
  const clean = typeof rawEpisodeTitle === 'string' ? rawEpisodeTitle.replace(/\s+/g, ' ').trim() : '';
  const slugStr = typeof episodeSlug === 'string' ? episodeSlug.trim() : '';
  let epNum = null;
  const epMatch = clean.match(/(?:tập|ep\.?|episode|(?:更新至\s*)?第)\s*0*(\d+)(?:\s*[集话期章回])?/iu);
  if (epMatch) {
    epNum = Number.parseInt(epMatch[1], 10);
  } else {
    const slugMatch = slugStr.match(/(?:^|[-_:])(?:ep|tap)[-_]?0*(\d+)$/i);
    if (slugMatch) {
      epNum = Number.parseInt(slugMatch[1], 10);
    }
  }

  if (!clean || /^(?:全集|完结|已完结|大结局|正片|full|hd\s*中字|中字|蓝光|超清|高清|tc|ts|抢先版?|完整版)$/iu.test(clean)) {
    return epNum && epNum > 0 ? `Tập ${epNum}` : 'Full';
  }

  if (CJK_FOREIGN_RE.test(clean)) {
    const stripped = clean
      .replace(/(?:全集|完结|已完结|大结局|正片|HD\s*中字|中文字幕|中字|蓝光|超清|高清|HD|TC|TS|抢先版?|完整版)/giu, ' ')
      .trim();
    const langLabel = normalizeLangLabel(stripped);
    if (epNum && epNum > 0) {
      return langLabel ? `Tập ${epNum} (${langLabel})` : `Tập ${epNum}`;
    }
    return langLabel ? `Full · ${langLabel}` : 'Full';
  }

  return cleanEpisodeTitle(clean, epNum, { title, isSingleMovie: !(epNum && epNum > 0) });
}

export function formatPlaybackServerLabel(rawLabel, index = 0) {
  const raw = String(rawLabel ?? '');
  let variant = '';
  if (/(?:thuyết\s*minh|thuyet\s*minh|thuyet-minh|\btm\b)/i.test(raw)) {
    variant = 'Thuyết minh';
  } else if (/(?:lồng\s*tiếng|long\s*tieng|long-tieng|\blt\b|\bdub(?:bed)?\b)/i.test(raw)) {
    variant = 'Lồng tiếng';
  } else if (/(?:vietsub|viet\s*sub|phụ\s*đề\s*việt|sub\s*việt)/i.test(raw)) {
    variant = 'Vietsub';
  }
  const num = Number.isInteger(index) && index >= 0 ? index + 1 : 1;
  return variant ? `Máy chủ ${num} · ${variant}` : `Máy chủ ${num}`;
}

export function sanitizePlaybackSources(sources) {
  if (!Array.isArray(sources)) {
    return [];
  }
  return sources.map((src, idx) => {
    if (!src || typeof src !== 'object') {
      return src;
    }
    const label = formatPlaybackServerLabel(src.label || src.serverName, idx);
    return {
      ...src,
      label,
      serverName: label,
    };
  });
}

export function sanitizePublicTitleSummary(item) {
  if (!item || typeof item !== 'object') {
    return item;
  }
  const {
    source: _source,
    sourceLabel: _sourceLabel,
    providerLabel: _providerLabel,
    provider: _provider,
    ...rest
  } = item;
  return rest;
}

export function sanitizePublicTitleDetail(detail) {
  if (!detail || typeof detail !== 'object') {
    return detail;
  }
  const cleanSummary = sanitizePublicTitleSummary(detail);
  const sanitizeEpisode = (ep) => {
    if (!ep || typeof ep !== 'object' || !Array.isArray(ep.availableServers)) {
      return ep;
    }
    return {
      ...ep,
      availableServers: ep.availableServers.map((srv, idx) => formatPlaybackServerLabel(srv, idx)),
    };
  };

  let nextSeoMeta = cleanSummary.seoMeta;
  if (nextSeoMeta && typeof nextSeoMeta === 'object' && !Array.isArray(nextSeoMeta)) {
    const {
      source: _source,
      sourceLabel: _sourceLabel,
      provider: _provider,
      providerLabel: _providerLabel,
      ...seoRest
    } = nextSeoMeta;
    nextSeoMeta = seoRest;
  }

  return {
    ...cleanSummary,
    ...(Array.isArray(cleanSummary.relatedTitles)
      ? { relatedTitles: cleanSummary.relatedTitles.map(sanitizePublicTitleSummary) }
      : {}),
    ...(Array.isArray(cleanSummary.episodes)
      ? { episodes: cleanSummary.episodes.map(sanitizeEpisode) }
      : {}),
    ...(Array.isArray(cleanSummary.seasons)
      ? {
          seasons: cleanSummary.seasons.map((season) =>
            season && typeof season === 'object'
              ? {
                  ...season,
                  ...(Array.isArray(season.episodes)
                    ? { episodes: season.episodes.map(sanitizeEpisode) }
                    : {}),
                }
              : season
          ),
        }
      : {}),
    ...(nextSeoMeta !== cleanSummary.seoMeta ? { seoMeta: nextSeoMeta } : {}),
  };
}

export function sanitizePublicHomeCatalog(home) {
  if (!home || typeof home !== 'object') {
    return home;
  }
  return {
    ...home,
    featured: home.featured ? sanitizePublicTitleSummary(home.featured) : null,
    rails: Array.isArray(home.rails)
      ? home.rails.map((r) => ({
          ...r,
          items: Array.isArray(r.items) ? r.items.map(sanitizePublicTitleSummary) : [],
        }))
      : [],
    sources: [],
  };
}
