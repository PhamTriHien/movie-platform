import { env } from '../../config/env.js';

const HISTORICAL_CN_RE =
  /公主|皇上|皇帝|王爷|穿越|种田|修仙|仙界|武侠|江湖|大唐|大明|大宋|大清|三国|将军|侯爷|郡主|太后|太子|陛下|殿下|娘子|夫君|相公|公子|姑娘|客官|掌柜|小二|衙门|官府|银子|文钱|镖局|古装|朝堂|微臣|本王|本宫|奴才|属下|草民|师父|师兄|师妹|师姐|师弟|在下|阁下|cổ trang|kiếm hiệp|tiên hiệp|xuyên không|cung đấu|võ hiệp/iu;

const HISTORICAL_KR_JP_RE = /전하|폐하|나리|대감|마님|殿|拙者|将軍|姫|samurai|joseon|sageuk|jidaigeki/iu;
const KR_JP_HISTORICAL_GENRE_RE = /cổ trang|lịch sử|kiếm hiệp|võ hiệp|historical|period/iu;
const CJK_CHAR_RE = /[\u4e00-\u9fff]/;
const HANGUL_CHAR_RE = /[\uac00-\ud7af]/;
const KANA_CHAR_RE = /[\u3040-\u30ff]/;
const LLM_CIRCUIT_COOLDOWN_MS = 60 * 1000;
const LLM_CONSECUTIVE_FAILURE_COOLDOWN_MS = 30 * 1000;
const LLM_CONSECUTIVE_FAILURE_LIMIT = 2;
const LLM_TIMEOUT_MS = 22000;
let llmCircuitOpenUntilMs = 0;
let consecutiveLlmFailures = 0;

function recordLlmTransientFailure() {
  consecutiveLlmFailures += 1;
  if (consecutiveLlmFailures >= LLM_CONSECUTIVE_FAILURE_LIMIT) {
    llmCircuitOpenUntilMs = Date.now() + LLM_CONSECUTIVE_FAILURE_COOLDOWN_MS;
    consecutiveLlmFailures = 0;
  }
}
const CURRENCY_WEN_RE =
  /([一二两三四五六七八九十几半\d]+)\s*文(?!章|字|化|学|件|明|人|武|官|房|雅|案|书|本|钱)/gu;

const PROTECTED_VI_COMPOUNDS = [
  'bạn đồng hành',
  'làm bạn',
  'kết bạn',
  'bầu bạn',
  'tình bạn',
  'người bạn',
  'bạn thân',
  'bạn đời',
  'bạn học',
  'bạn cũ',
  'bạn mới',
  'bạn tốt',
  'bạn gái',
  'bạn trai',
  'bạn bè',
  'tôi luyện',
  'tôi tớ',
  'tôi đòi',
  'tôi trung',
  'bề tôi',
  'vua tôi',
];

const HISTORICAL_CN_ARTIFACTS = [
  {
    pattern: /(?<![\p{L}\p{N}_])văn bản(?![\p{L}\p{N}_])/giu,
    replacement: 'văn tiền',
    requiresRaw: (raw) => /文/.test(raw) && !/文章|文件|文本|文书/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])trà chiên(?![\p{L}\p{N}_])/giu,
    replacement: 'trà sao',
  },
  {
    pattern: /(?<![\p{L}\p{N}_])chiếc ô tô(?![\p{L}\p{N}_])/giu,
    replacement: 'chiếc xe ngựa',
    requiresRaw: (raw) => /车/.test(raw) && !/汽车|轿车|跑车|火车|动车/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])(?:ô tô|xe hơi)(?![\p{L}\p{N}_])/giu,
    replacement: 'xe ngựa',
    requiresRaw: (raw) => /车/.test(raw) && !/汽车|轿车|跑车|火车|动车/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])(?:du hành khắp sảnh|du hành qua sảnh|xuyên qua đại sảnh|du hành thời gian)(?![\p{L}\p{N}_])/giu,
    replacement: 'xuyên không',
    requiresRaw: (raw) => /穿越/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])(?:người vợ nhỏ|vợ nhỏ)(?![\p{L}\p{N}_])/giu,
    replacement: 'hiền thê',
    requiresRaw: (raw) => /娇妻|娘子/.test(raw),
  },
  {
    pattern: /Hoa Dung Đồ(?:\s+và)?\s+Hóa Dung(?:\s+Đạo)?|Hoa Dung Đồ\s+Hoa Dung Đạo|Hóa Dung Đạo/giu,
    replacement: 'Hoa Dung Đạo',
  },
  {
    pattern: /(?<![\p{L}\p{N}_])Zheng Guanxi(?![\p{L}\p{N}_])/giu,
    replacement: 'Trấn Quan Tây',
  },
  {
    pattern: /(?<![\p{L}\p{N}_])cậu bé(?![\p{L}\p{N}_])/giu,
    replacement: 'tiểu ca',
    requiresRaw: (raw) => /小伙子/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])(?:cửa hàng trưởng|quản lý cửa hàng)(?![\p{L}\p{N}_])/giu,
    replacement: 'chưởng quầy',
    requiresRaw: (raw) => /掌柜/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])(?:nhân viên phục vụ|phục vụ bàn)(?![\p{L}\p{N}_])/giu,
    replacement: 'tiểu nhị',
    requiresRaw: (raw) => /小二|伙计/.test(raw),
  },
  {
    pattern: /(?<![\p{L}\p{N}_])khách hàng(?![\p{L}\p{N}_])/giu,
    replacement: 'khách quan',
    requiresRaw: (raw) => /客官/.test(raw),
  },
];

function applyMatchedCase(sample, replacement) {
  if (!sample) return replacement;
  if (sample === sample.toUpperCase() && sample !== sample.toLowerCase()) {
    return replacement.toUpperCase();
  }
  if (/^\p{Lu}/u.test(sample)) {
    return replacement.charAt(0).toUpperCase() + replacement.slice(1);
  }
  return replacement;
}

function replaceWithCase(text, regex, replacement) {
  return text.replace(regex, (match) => applyMatchedCase(match, replacement));
}

function protectCompounds(text) {
  const saved = [];
  let masked = text;
  for (const compound of PROTECTED_VI_COMPOUNDS) {
    const escaped = compound.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const re = new RegExp(`(?<![\\p{L}\\p{N}_])${escaped}(?![\\p{L}\\p{N}_])`, 'giu');
    masked = masked.replace(re, (match) => {
      const token = `\uE000${saved.length}\uE001`;
      saved.push(match);
      return token;
    });
  }
  return { masked, saved };
}

function restoreCompounds(text, saved) {
  return text.replace(/\uE000(\d+)\uE001/g, (_, rawIdx) => saved[Number(rawIdx)] || '');
}

function resolveHistoricalPronouns(rawLine, prevRawLine) {
  let self = 'ta';
  let other = 'ngươi';

  const applyFrom = (src) => {
    if (!src) return false;
    let matched = false;
    if (/陛下|皇上/.test(src)) {
      self = 'thần';
      other = 'Bệ hạ';
      matched = true;
    } else if (/殿下|太子/.test(src)) {
      self = 'thuộc hạ';
      other = 'Điện hạ';
      matched = true;
    } else if (/草民|小人/.test(src) || /大人/.test(src)) {
      if (/草民|小人/.test(src)) self = 'tiểu nhân';
      if (/大人/.test(src)) other = 'đại nhân';
      matched = true;
    } else if (/夫君|相公/.test(src)) {
      self = 'thiếp';
      other = 'phu quân';
      matched = true;
    } else if (/娘子|娇妻|妻子/.test(src)) {
      self = 'ta';
      other = 'nàng';
      matched = true;
    } else if (/师父|师傅/.test(src)) {
      self = 'đệ tử';
      other = 'sư phụ';
      matched = true;
    } else if (/娘亲|母亲|爹|父亲/.test(src)) {
      self = 'con';
      matched = true;
    } else if (/大哥|师兄/.test(src)) {
      self = 'đệ';
      other = 'huynh';
      matched = true;
    } else if (/师姐|姐姐/.test(src)) {
      self = 'muội';
      other = 'tỷ';
      matched = true;
    }

    if (/将军/.test(src) && !/本将军/.test(src)) {
      other = 'Tướng quân';
      matched = true;
    } else if (/公子/.test(src)) {
      other = 'công tử';
      matched = true;
    } else if (/姑娘|小姐/.test(src)) {
      other = 'cô nương';
      matched = true;
    } else if (/小伙子/.test(src)) {
      other = 'tiểu ca';
      matched = true;
    }
    return matched;
  };

  const hadDirectCue = applyFrom(rawLine);
  if (!hadDirectCue && prevRawLine && !/(?:(?<!\.\.)\.|[。！？?!])\s*$/.test(prevRawLine)) {
    applyFrom(prevRawLine);
  }
  return { self, other };
}

function resolveModernPronouns(rawLine) {
  let self = null;
  let other = null;
  if (/妈|妈妈|爸|爸爸|\bmom\b|\bmother\b|\bdad\b|\bfather\b/iu.test(rawLine)) {
    self = 'con';
  } else if (/师父|师傅|老师|教授|\bprofessor\b|\bteacher\b/iu.test(rawLine)) {
    self = 'em';
    other = 'thầy';
  } else if (/哥哥|大哥/.test(rawLine)) {
    self = 'em';
    other = 'anh';
  } else if (/姐姐/.test(rawLine)) {
    self = 'em';
    other = 'chị';
  } else if (/老板|总裁|\bboss\b/iu.test(rawLine)) {
    other = 'sếp';
  }
  return { self, other };
}

function localizeSingleHistoricalCnLine(line, rawLine, prevRawLine) {
  let out = String(line || '').trim();
  if (!out) return '';

  for (const rule of HISTORICAL_CN_ARTIFACTS) {
    if (rule.requiresRaw && !rule.requiresRaw(rawLine)) continue;
    out = replaceWithCase(out, rule.pattern, rule.replacement);
  }

  const { self, other } = resolveHistoricalPronouns(rawLine, prevRawLine);
  const { masked, saved } = protectCompounds(out);
  let next = masked;

  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])cảm ơn bạn(?![\p{L}\p{N}_])/giu, 'đa tạ');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])xin lỗi bạn(?![\p{L}\p{N}_])/giu, 'thứ lỗi');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])chúng tôi(?![\p{L}\p{N}_])/giu, 'chúng ta');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])các bạn(?![\p{L}\p{N}_])/giu, 'các ngươi');

  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])cô\s+(?:ấy|ta)(?![\p{L}\p{N}_])/giu, 'nàng');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])anh\s+(?:ấy|ta)(?![\p{L}\p{N}_])/giu, 'hắn');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])tôi(?![\p{L}\p{N}_])/giu, self);
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])bạn(?![\p{L}\p{N}_])/giu, other);

  return restoreCompounds(next, saved).replace(/\s{2,}/g, ' ').trim();
}

function resolveHistoricalKrJpPronouns(rawLine, prevRawLine) {
  let self = 'ta';
  let other = 'ngươi';

  const applyFrom = (src) => {
    if (!src) return false;
    let matched = false;
    if (/폐하|陛下|天皇/.test(src)) {
      self = 'thần';
      other = 'Bệ hạ';
      matched = true;
    } else if (/전하|주상|殿下/.test(src)) {
      self = 'thần';
      other = 'Điện hạ';
      matched = true;
    } else if (/마마|중전|대비/.test(src)) {
      self = 'thần';
      other = 'Nương nương';
      matched = true;
    } else if (/お館様|御館様|殿/.test(src)) {
      self = 'thuộc hạ';
      other = 'chủ công';
      matched = true;
    } else if (/将軍/.test(src)) {
      self = 'thuộc hạ';
      other = 'Tướng quân';
      matched = true;
    } else if (/姫/.test(src)) {
      self = 'thuộc hạ';
      other = 'Công chúa';
      matched = true;
    } else if (/나리|대감|영감/.test(src)) {
      self = 'tiểu nhân';
      other = 'đại nhân';
      matched = true;
    } else if (/마님/.test(src)) {
      other = 'phu nhân';
      matched = true;
    } else if (/아씨|낭자/.test(src)) {
      other = 'tiểu thư';
      matched = true;
    } else if (/스승님|사부|師匠/.test(src)) {
      self = 'đệ tử';
      other = 'sư phụ';
      matched = true;
    } else if (/先生/.test(src)) {
      self = 'tại hạ';
      other = 'tiên sinh';
      matched = true;
    } else if (/어머니|어마마마|아버지|아바마마|父上|母上/.test(src)) {
      self = 'con';
      matched = true;
    } else if (/오라버니|형님/.test(src)) {
      self = 'đệ';
      other = 'huynh';
      matched = true;
    } else if (/언니|누님/.test(src)) {
      self = 'muội';
      other = 'tỷ';
      matched = true;
    }

    if (/소신/.test(src)) {
      self = 'thần';
      matched = true;
    } else if (/소녀/.test(src)) {
      self = 'tiểu nữ';
      matched = true;
    } else if (/소인/.test(src)) {
      self = 'tiểu nhân';
      matched = true;
    } else if (/拙者|それがし|某/.test(src)) {
      self = 'tại hạ';
      matched = true;
    }

    if (/貴殿/.test(src)) {
      other = 'các hạ';
      matched = true;
    } else if (/お主|そなた|お前/.test(src)) {
      other = 'ngươi';
      matched = true;
    }
    return matched;
  };

  const hadDirectCue = applyFrom(rawLine);
  if (!hadDirectCue && prevRawLine && !/(?:(?<!\.\.)\.|[。！？?!])\s*$/.test(prevRawLine)) {
    applyFrom(prevRawLine);
  }
  return { self, other };
}

function localizeSingleHistoricalKrJpLine(line, rawLine, prevRawLine) {
  let out = String(line || '').trim();
  if (!out) return '';

  const { self, other } = resolveHistoricalKrJpPronouns(rawLine, prevRawLine);
  const { masked, saved } = protectCompounds(out);
  let next = masked;

  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])cảm ơn bạn(?![\p{L}\p{N}_])/giu, 'đa tạ');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])xin lỗi bạn(?![\p{L}\p{N}_])/giu, 'thất lễ');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])chúng tôi(?![\p{L}\p{N}_])/giu, 'chúng ta');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])các bạn(?![\p{L}\p{N}_])/giu, 'các vị');

  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])cô\s+(?:ấy|ta)(?![\p{L}\p{N}_])/giu, 'nàng');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])anh\s+(?:ấy|ta)(?![\p{L}\p{N}_])/giu, 'hắn');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])tôi(?![\p{L}\p{N}_])/giu, self);
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])bạn(?![\p{L}\p{N}_])/giu, other);

  return restoreCompounds(next, saved).replace(/\s{2,}/g, ' ').trim();
}

function sampleLinesEvenly(lines, maxSamples = 60) {
  if (!Array.isArray(lines) || lines.length === 0) return [];
  const nonEmpty = lines.filter((line) => typeof line === 'string' && line.trim());
  if (nonEmpty.length <= maxSamples) return nonEmpty;
  const sampled = [];
  const step = nonEmpty.length / maxSamples;
  for (let i = 0; i < maxSamples; i += 1) {
    sampled.push(nonEmpty[Math.floor(i * step)]);
  }
  return sampled;
}

function localizeSingleModernLine(line, rawLine) {
  let out = String(line || '').trim();
  if (!out) return '';

  const { masked, saved } = protectCompounds(out);
  let next = masked;
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])cảm ơn bạn(?![\p{L}\p{N}_])/giu, 'cảm ơn');
  next = replaceWithCase(next, /(?<![\p{L}\p{N}_])xin lỗi bạn(?![\p{L}\p{N}_])/giu, 'xin lỗi');

  const { self, other } = resolveModernPronouns(rawLine);
  if (self) {
    next = replaceWithCase(next, /(?<![\p{L}\p{N}_])tôi(?![\p{L}\p{N}_])/giu, self);
  }
  if (other) {
    next = replaceWithCase(next, /(?<![\p{L}\p{N}_])bạn(?![\p{L}\p{N}_])/giu, other);
  }
  return restoreCompounds(next, saved).replace(/\s{2,}/g, ' ').trim();
}

export function detectFilmRegister(context = {}, sourceLines = []) {
  const sampledLines = sampleLinesEvenly(sourceLines, 60);
  const sampleText = [
    context.title,
    context.originalTitle,
    context.synopsis,
    Array.isArray(context.genres) ? context.genres.join(' ') : '',
    ...sampledLines,
  ]
    .filter(Boolean)
    .join(' ');

  const lang = String(context.sourceLanguage || '').trim().toLowerCase();
  const country = String(context.countryName || '').trim().toLowerCase();
  const isKrJpContext =
    lang.startsWith('ko') ||
    lang.startsWith('ja') ||
    HANGUL_CHAR_RE.test(sampleText) ||
    KANA_CHAR_RE.test(sampleText) ||
    country.includes('hàn') ||
    country.includes('nhật') ||
    /\b(?:korea|korean|japan|japanese)\b/i.test(country);

  if (HISTORICAL_KR_JP_RE.test(sampleText)) {
    return 'historical_kr_jp';
  }
  if (isKrJpContext && KR_JP_HISTORICAL_GENRE_RE.test(sampleText)) {
    return 'historical_kr_jp';
  }
  if (!isKrJpContext && HISTORICAL_CN_RE.test(sampleText)) {
    return 'historical_cn';
  }
  if (isKrJpContext) {
    return 'modern_general';
  }
  if (lang.startsWith('zh') || CJK_CHAR_RE.test(sampleText) || country.includes('trung')) {
    return 'modern_cn';
  }
  return 'modern_general';
}

export function resolveGoogleSourceLang(sourceLanguage, sourceLines = []) {
  const clean = String(sourceLanguage || '').trim().toLowerCase();
  if (clean.startsWith('zh')) return 'zh-CN';
  if (clean.startsWith('en')) return 'en';
  if (clean.startsWith('ja')) return 'ja';
  if (clean.startsWith('ko')) return 'ko';
  if (clean.startsWith('th')) return 'th';
  if (clean.startsWith('fr')) return 'fr';
  if (clean.startsWith('es')) return 'es';

  const joined = sampleLinesEvenly(sourceLines, 60).join(' ');
  const hangulCount = (joined.match(new RegExp(HANGUL_CHAR_RE.source, 'g')) || []).length;
  const kanaCount = (joined.match(new RegExp(KANA_CHAR_RE.source, 'g')) || []).length;
  const cjkCount = (joined.match(new RegExp(CJK_CHAR_RE.source, 'g')) || []).length;

  if (kanaCount >= 3) return 'ja';
  if (hangulCount >= 3) return 'ko';
  if (cjkCount >= 3) return 'zh-CN';
  return 'auto';
}

export function preprocessSourceLinesForTranslation(
  rawLines,
  { register = 'modern_general', sourceLanguage = '' } = {}
) {
  if (!Array.isArray(rawLines)) return [];
  const isCjkContext =
    register === 'historical_cn' ||
    register === 'modern_cn' ||
    String(sourceLanguage || '').trim().toLowerCase().startsWith('zh');

  return rawLines.map((line) => {
    const clean = String(line || '').replace(/[\r\n]+/g, ' ').trim();
    if (!clean) return '';
    if (register === 'historical_cn' || (isCjkContext && CJK_CHAR_RE.test(clean))) {
      return clean.replace(CURRENCY_WEN_RE, '$1文钱');
    }
    return clean;
  });
}

export function localizeVietnameseFilmLines(
  translatedLines,
  rawSourceLines = [],
  { register = 'modern_general' } = {}
) {
  if (!Array.isArray(translatedLines)) return [];
  return translatedLines.map((line, idx) => {
    const rawLine = String(rawSourceLines[idx] || '');
    const prevRawLine = idx > 0 ? String(rawSourceLines[idx - 1] || '') : '';
    if (register === 'historical_cn') {
      return localizeSingleHistoricalCnLine(line, rawLine, prevRawLine);
    }
    if (register === 'historical_kr_jp') {
      return localizeSingleHistoricalKrJpLine(line, rawLine, prevRawLine);
    }
    return localizeSingleModernLine(line, rawLine);
  });
}

function buildLlmPrompt(lines, context) {
  const registerDesc =
    context.register === 'historical_cn'
      ? 'Cổ trang / Xuyên không / Kiếm hiệp Trung Quốc (xưng hô ta/ngươi, ta/nàng, phu quân/nương tử, huynh/muội, đa tạ, tiểu ca, chưởng quầy, văn tiền, lượng bạc, tuyệt đối tránh tôi/bạn hiện đại)'
      : context.register === 'historical_kr_jp'
        ? 'Cổ trang Hàn/Nhật (xưng hô phù hợp vai vế, lịch sự trang trọng)'
        : 'Hiện đại tự nhiên, văn nói phim ảnh gần gũi theo đúng vai vế';

  const parts = [
    'Bạn là biên dịch viên phụ đề & lồng tiếng phim chuyên nghiệp sang tiếng Việt.',
    context.title ? `Tên phim: ${context.title}${context.originalTitle ? ` (${context.originalTitle})` : ''}` : null,
    Array.isArray(context.genres) && context.genres.length > 0 ? `Thể loại: ${context.genres.join(', ')}` : null,
    context.synopsis ? `Tóm tắt: ${String(context.synopsis).slice(0, 220)}` : null,
    `Phong cách & xưng hô bắt buộc: ${registerDesc}.`,
    Array.isArray(context.previousLines) && context.previousLines.length > 0
      ? `Các câu liền trước để giữ mạch xưng hô: ${JSON.stringify(context.previousLines.slice(-4))}`
      : null,
    'Dịch ngắn gọn để đọc lồng tiếng khớp nhịp phim, sửa lỗi đồng âm ASR theo ngữ cảnh nhưng không bịa thêm ý.',
    `Trả về DUY NHẤT JSON object dạng {"lines":[...]} có ĐÚNG ${lines.length} phần tử theo đúng thứ tự.`,
    `Đầu vào JSON: ${JSON.stringify(lines)}`,
  ].filter(Boolean);

  return parts.join('\n');
}

function parseLlmLinesResponse(rawText, expectedLength) {
  if (typeof rawText !== 'string' || !rawText.trim()) return null;
  let candidate = rawText.trim();
  const fenced = candidate.match(/```(?:json)?\s*([\s\S]*?)```/i);
  if (fenced) {
    candidate = fenced[1].trim();
  }
  const objMatch = candidate.match(/\{[\s\S]*\}/);
  if (objMatch) {
    candidate = objMatch[0];
  }
  try {
    const parsed = JSON.parse(candidate);
    if (!Array.isArray(parsed?.lines) || parsed.lines.length !== expectedLength) {
      return null;
    }
    return parsed.lines.map((item) => String(item || '').replace(/[\r\n]+/g, ' ').trim());
  } catch {
    return null;
  }
}

export function resetLlmCircuitBreaker() {
  llmCircuitOpenUntilMs = 0;
  consecutiveLlmFailures = 0;
}

export async function translateBatchWithLlm(lines, context = {}) {
  const apiKey = String(env.translationLlmApiKey || '').trim();
  if (!apiKey || !Array.isArray(lines) || lines.length === 0) {
    return null;
  }
  if (Date.now() < llmCircuitOpenUntilMs) {
    return null;
  }

  const prompt = buildLlmPrompt(lines, context);
  const provider = String(env.translationLlmProvider || 'openai').trim().toLowerCase();
  const model = String(env.translationLlmModel || 'gemini-2.5-flash').trim();

  try {
    if (provider === 'gemini') {
      const base = env.translationLlmBaseUrl || 'https://generativelanguage.googleapis.com/v1beta';
      const url = `${base}/models/${encodeURIComponent(model)}:generateContent?key=${encodeURIComponent(apiKey)}`;
      const generationConfig = {
        temperature: 0.2,
        responseMimeType: 'application/json',
        ...(/^gemini-2\.5-/i.test(model) ? { thinkingConfig: { thinkingBudget: 0 } } : {}),
      };
      const response = await fetch(url, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body: JSON.stringify({
          contents: [{ parts: [{ text: prompt }] }],
          generationConfig,
        }),
        signal: AbortSignal.timeout(LLM_TIMEOUT_MS),
      });
      if (!response.ok) {
        if (response.status === 401 || response.status === 403 || response.status === 429) {
          llmCircuitOpenUntilMs = Date.now() + LLM_CIRCUIT_COOLDOWN_MS;
          consecutiveLlmFailures = 0;
        } else if (response.status >= 500) {
          recordLlmTransientFailure();
        }
        return null;
      }
      const payload = await response.json();
      const text = payload?.candidates?.[0]?.content?.parts?.[0]?.text;
      const parsed = parseLlmLinesResponse(text, lines.length);
      if (parsed) {
        consecutiveLlmFailures = 0;
        return parsed;
      }
      recordLlmTransientFailure();
      return null;
    }

    const base = env.translationLlmBaseUrl || 'https://api.openai.com/v1';
    const response = await fetch(`${base}/chat/completions`, {
      method: 'POST',
      headers: {
        'content-type': 'application/json',
        authorization: `Bearer ${apiKey}`,
      },
      body: JSON.stringify({
        model,
        temperature: 0.2,
        response_format: { type: 'json_object' },
        messages: [{ role: 'user', content: prompt }],
      }),
      signal: AbortSignal.timeout(LLM_TIMEOUT_MS),
    });
    if (!response.ok) {
      if (response.status === 401 || response.status === 403 || response.status === 429) {
        llmCircuitOpenUntilMs = Date.now() + LLM_CIRCUIT_COOLDOWN_MS;
        consecutiveLlmFailures = 0;
      } else if (response.status >= 500) {
        recordLlmTransientFailure();
      }
      return null;
    }
    const payload = await response.json();
    const text = payload?.choices?.[0]?.message?.content;
    const parsed = parseLlmLinesResponse(text, lines.length);
    if (parsed) {
      consecutiveLlmFailures = 0;
      return parsed;
    }
    recordLlmTransientFailure();
    return null;
  } catch {
    recordLlmTransientFailure();
    return null;
  }
}
