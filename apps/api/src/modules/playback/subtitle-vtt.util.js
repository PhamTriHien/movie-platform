const GENERIC_ASS_STYLES = new Set([
  'default',
  'normal',
  'main',
  'top',
  'bottom',
  'sign',
  'signs',
  'title',
  'titles',
  'credits',
  'credit',
  'note',
  'notes',
  'italic',
  'italics',
  'bold',
  'dialogue',
  'dialog',
  'sub',
  'subs',
  'subtitle',
  'subtitles',
  'eng',
  'en',
  'vi',
  'vie',
  'zh',
  'chs',
  'cht',
  'jp',
  'ja',
  'kr',
  'ko',
]);

const VTT_VOICE_OPEN_RE = /<v(?:\.[^\s>]+)*\s+([^>]+)>/i;
const STRUCTURED_ASR_VOICE_RE = /^(spk_\d+)\|(male|female|unknown)\|(deep|mid|high)$/i;

function pad2(value) {
  return String(value).padStart(2, '0');
}

function pad3(value) {
  return String(value).padStart(3, '0');
}

export function sanitizeSpeakerLabel(raw) {
  return String(raw ?? '')
    .replace(/[\u0000-\u001f\u007f<>]+/g, ' ')
    .replace(/\s+/g, ' ')
    .trim()
    .slice(0, 64);
}

export function parseVttVoiceTag(rawTag) {
  const clean = sanitizeSpeakerLabel(rawTag);
  if (!clean) {
    return null;
  }
  const structured = clean.match(STRUCTURED_ASR_VOICE_RE);
  if (structured) {
    return {
      speaker: structured[1].toLowerCase(),
      gender: structured[2].toLowerCase(),
      pitchBand: structured[3].toLowerCase(),
    };
  }
  return { speaker: clean };
}

export function formatVttVoiceTag(cue) {
  const speaker = sanitizeSpeakerLabel(cue?.speaker);
  if (!speaker) {
    return '';
  }
  const gender = typeof cue?.gender === 'string' ? cue.gender.trim().toLowerCase() : '';
  const pitchBand = typeof cue?.pitchBand === 'string' ? cue.pitchBand.trim().toLowerCase() : '';
  if (
    /^spk_\d+$/i.test(speaker) &&
    (gender === 'male' || gender === 'female' || gender === 'unknown') &&
    (pitchBand === 'deep' || pitchBand === 'mid' || pitchBand === 'high')
  ) {
    return `${speaker.toLowerCase()}|${gender}|${pitchBand}`;
  }
  return speaker;
}

export function normalizeCueTimestamp(rawTs) {
  const clean = String(rawTs || '').trim().replace(',', '.');
  const match = clean.match(/^(?:(\d{1,2}):)?(\d{1,2}):(\d{1,2})(?:\.(\d{1,3}))?$/);
  if (!match) {
    return null;
  }
  const hasHours = match[1] !== undefined;
  const hours = hasHours ? Number.parseInt(match[1], 10) : 0;
  const minutes = Number.parseInt(match[2], 10);
  const seconds = Number.parseInt(match[3], 10);
  const millis = Number.parseInt((match[4] || '0').padEnd(3, '0'), 10);
  if (minutes >= 60 || seconds >= 60) {
    return null;
  }
  return `${pad2(hours)}:${pad2(minutes)}:${pad2(seconds)}.${pad3(millis)}`;
}

export function formatVttTimestamp(totalSeconds) {
  const safeMs = Math.max(0, Math.round(Number(totalSeconds || 0) * 1000));
  const hours = Math.floor(safeMs / 3600000);
  const minutes = Math.floor((safeMs % 3600000) / 60000);
  const seconds = Math.floor((safeMs % 60000) / 1000);
  const millis = safeMs % 1000;
  return `${pad2(hours)}:${pad2(minutes)}:${pad2(seconds)}.${pad3(millis)}`;
}

export function parseVttTimestampToSeconds(rawTs) {
  const normalized = normalizeCueTimestamp(rawTs);
  if (!normalized) {
    return null;
  }
  const [hh, mm, ssMs] = normalized.split(':');
  const [ss, ms] = ssMs.split('.');
  return (
    Number.parseInt(hh, 10) * 3600 +
    Number.parseInt(mm, 10) * 60 +
    Number.parseInt(ss, 10) +
    Number.parseInt(ms, 10) / 1000
  );
}

function cleanCueLine(line) {
  return String(line || '')
    .replace(/\{\\[^}]*\}/g, '')
    .replace(/<[^>]+>/g, '')
    .replace(/[ \t]+/g, ' ')
    .trim();
}

function splitAssFields(rawPayload, maxParts) {
  const parts = [];
  let start = 0;
  for (let i = 0; i < maxParts - 1; i += 1) {
    const commaIdx = rawPayload.indexOf(',', start);
    if (commaIdx === -1) {
      parts.push(rawPayload.slice(start));
      start = rawPayload.length;
      break;
    }
    parts.push(rawPayload.slice(start, commaIdx));
    start = commaIdx + 1;
  }
  if (parts.length < maxParts) {
    parts.push(rawPayload.slice(start));
  }
  return parts;
}

function extractAssSpeaker(parts, nameIdx, styleIdx) {
  const rawName = nameIdx >= 0 ? sanitizeSpeakerLabel(parts[nameIdx]) : '';
  if (rawName && !GENERIC_ASS_STYLES.has(rawName.toLowerCase())) {
    return rawName;
  }
  const rawStyle = styleIdx >= 0 ? sanitizeSpeakerLabel(parts[styleIdx]) : '';
  if (rawStyle && !GENERIC_ASS_STYLES.has(rawStyle.toLowerCase())) {
    return rawStyle;
  }
  return '';
}

export function assToWebVtt(rawText) {
  if (typeof rawText !== 'string') {
    return 'WEBVTT\n\n';
  }
  const normalized = rawText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').trim();
  if (!normalized) {
    return 'WEBVTT\n\n';
  }

  const lines = normalized.split('\n');
  let inEvents = false;
  let fields = ['layer', 'start', 'end', 'style', 'name', 'marginl', 'marginr', 'marginv', 'effect', 'text'];
  let startIdx = 1;
  let endIdx = 2;
  let styleIdx = 3;
  let nameIdx = 4;
  let textIdx = 9;
  const blocks = [];

  for (const rawLine of lines) {
    const trimmed = rawLine.trim();
    if (!trimmed) continue;

    if (/^\[[^\]]+\]$/.test(trimmed)) {
      inEvents = /^\[Events\]$/i.test(trimmed);
      continue;
    }
    if (!inEvents) continue;

    if (/^Format:/i.test(trimmed)) {
      fields = trimmed
        .slice(7)
        .split(',')
        .map((field) => field.trim().toLowerCase());
      const sIdx = fields.indexOf('start');
      const eIdx = fields.indexOf('end');
      const stIdx = fields.indexOf('style');
      const nIdx = fields.indexOf('name');
      const tIdx = fields.indexOf('text');
      if (sIdx >= 0) startIdx = sIdx;
      if (eIdx >= 0) endIdx = eIdx;
      styleIdx = stIdx;
      nameIdx = nIdx;
      if (tIdx >= 0) textIdx = tIdx;
      continue;
    }

    if (!/^Dialogue:/i.test(trimmed)) continue;
    const payload = trimmed.slice(9).trimStart();
    const parts = splitAssFields(payload, Math.max(fields.length, textIdx + 1));
    const startTs = normalizeCueTimestamp(parts[startIdx]);
    const endTs = normalizeCueTimestamp(parts[endIdx]);
    if (!startTs || !endTs) continue;

    const startSec = parseVttTimestampToSeconds(startTs);
    const endSec = parseVttTimestampToSeconds(endTs);
    if (startSec === null || endSec === null || endSec <= startSec) continue;

    const rawDialogue = parts[textIdx] || '';
    if (/\{\\[^}]*p[1-9][^}]*\}/i.test(rawDialogue) && !/\{\\[^}]*p0[^}]*\}/i.test(rawDialogue)) {
      continue;
    }

    const cleanedText = rawDialogue
      .replace(/\{[^}]*\}/g, '')
      .replace(/\\[Nn]/g, '\n')
      .replace(/\\h/g, ' ')
      .split('\n')
      .map((line) => line.replace(/[ \t]+/g, ' ').trim())
      .filter(Boolean)
      .join('\n');

    if (!cleanedText) continue;
    const speaker = extractAssSpeaker(parts, nameIdx, styleIdx);
    const body = speaker ? `<v ${speaker}>${cleanedText}</v>` : cleanedText;
    blocks.push(`${startTs} --> ${endTs}\n${body}`);
  }

  return blocks.length > 0 ? `WEBVTT\n\n${blocks.join('\n\n')}\n` : 'WEBVTT\n\n';
}

export function srtToWebVtt(rawText) {
  if (typeof rawText !== 'string') {
    return 'WEBVTT\n\n';
  }
  const normalized = rawText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n').trim();
  if (!normalized) {
    return 'WEBVTT\n\n';
  }
  if (/\[Events\]/i.test(normalized) && /^Dialogue:/im.test(normalized)) {
    return assToWebVtt(normalized);
  }

  const lines = normalized.split('\n');
  const out = [];
  let inMetadataBlock = false;
  let inCue = false;

  for (let idx = 0; idx < lines.length; idx += 1) {
    const rawLine = lines[idx];
    const trimmed = rawLine.trim();

    if (idx === 0 && /^WEBVTT(?:\s|$)/i.test(trimmed)) {
      continue;
    }
    if (!trimmed) {
      inMetadataBlock = false;
      inCue = false;
      out.push('');
      continue;
    }
    if (!inCue && /^(?:NOTE|STYLE|REGION)(?:\s|$)/i.test(trimmed)) {
      inMetadataBlock = true;
      continue;
    }
    if (!inCue && /^X-TIMESTAMP-MAP\s*=/i.test(trimmed)) {
      continue;
    }
    if (inMetadataBlock) {
      continue;
    }

    const nextTrimmed = (lines[idx + 1] || '').trim();
    if (/^\d+$/.test(trimmed) && nextTrimmed.includes('-->')) {
      continue;
    }

    const tsMatch = trimmed.match(
      /^(\d{1,2}:)?\d{1,2}:\d{1,2}[,.]\d{1,3}\s*-->\s*(\d{1,2}:)?\d{1,2}:\d{1,2}[,.]\d{1,3}(.*)$/
    );
    if (tsMatch) {
      const arrowIdx = trimmed.indexOf('-->');
      const startPart = normalizeCueTimestamp(trimmed.slice(0, arrowIdx));
      const restPart = trimmed.slice(arrowIdx + 3).trim();
      const restTokens = restPart.split(/\s+/);
      const endPart = normalizeCueTimestamp(restTokens[0]);
      if (startPart && endPart) {
        inCue = true;
        inMetadataBlock = false;
        const settings = restTokens.slice(1).join(' ');
        out.push(settings ? `${startPart} --> ${endPart} ${settings}` : `${startPart} --> ${endPart}`);
        continue;
      }
    }

    out.push(rawLine.replace(/\{\\[^}]*\}/g, ''));
  }

  const body = out.join('\n').replace(/\n{3,}/g, '\n\n').trim();
  return body ? `WEBVTT\n\n${body}\n` : 'WEBVTT\n\n';
}

function copyCueSpeakerFields(target, source) {
  if (typeof source?.speaker === 'string' && source.speaker.trim()) {
    target.speaker = source.speaker.trim();
  }
  if (typeof source?.gender === 'string' && source.gender.trim()) {
    target.gender = source.gender.trim();
  }
  if (typeof source?.pitchBand === 'string' && source.pitchBand.trim()) {
    target.pitchBand = source.pitchBand.trim();
  }
  return target;
}

export function parseWebVttCues(vttText) {
  const safeVtt = srtToWebVtt(vttText);
  const blocks = safeVtt
    .replace(/^WEBVTT[^\n]*\n+/i, '')
    .split(/\n{2,}/)
    .map((block) => block.trim())
    .filter(Boolean);

  const cues = [];
  for (const block of blocks) {
    const lines = block.split('\n').map((line) => line.trim());
    const timingIdx = lines.findIndex((line) => line.includes('-->'));
    if (timingIdx < 0) {
      continue;
    }

    const timingLine = lines[timingIdx];
    const arrowIdx = timingLine.indexOf('-->');
    const startSeconds = parseVttTimestampToSeconds(timingLine.slice(0, arrowIdx));
    const endToken = timingLine.slice(arrowIdx + 3).trim().split(/\s+/)[0];
    const endSeconds = parseVttTimestampToSeconds(endToken);
    if (startSeconds === null || endSeconds === null || endSeconds <= startSeconds) {
      continue;
    }

    const payloadLines = lines.slice(timingIdx + 1);
    let voiceMeta = null;
    for (const rawPayloadLine of payloadLines) {
      const voiceMatch = rawPayloadLine.match(VTT_VOICE_OPEN_RE);
      if (voiceMatch) {
        voiceMeta = parseVttVoiceTag(voiceMatch[1]);
        if (voiceMeta) break;
      }
    }

    const text = payloadLines
      .map(cleanCueLine)
      .filter(Boolean)
      .join(' ')
      .replace(/\s+/g, ' ')
      .trim();
    if (!text) {
      continue;
    }

    const prev = cues[cues.length - 1];
    if (
      prev &&
      prev.text === text &&
      (prev.speaker || '') === (voiceMeta?.speaker || '') &&
      Math.abs(startSeconds - prev.endSeconds) <= 0.15
    ) {
      prev.endSeconds = Math.max(prev.endSeconds, endSeconds);
      continue;
    }

    const nextCue = {
      index: cues.length,
      startSeconds,
      endSeconds,
      text,
    };
    if (voiceMeta) {
      copyCueSpeakerFields(nextCue, voiceMeta);
    }
    cues.push(nextCue);
  }

  cues.sort((a, b) => a.startSeconds - b.startSeconds);
  return cues.map((cue, idx) => ({ ...cue, index: idx }));
}

export function parseXTimestampMapOffset(vttText) {
  if (typeof vttText !== 'string' || !vttText) return 0;
  const head = vttText.slice(0, 1024);
  const match = head.match(/^X-TIMESTAMP-MAP\s*=\s*(.+)$/im);
  if (!match) return 0;
  const value = match[1];
  const mpegtsMatch = value.match(/MPEGTS\s*:\s*(-?\d+)/i);
  if (!mpegtsMatch) return 0;
  const mpegtsTicks = Number(mpegtsMatch[1]);
  if (!Number.isFinite(mpegtsTicks)) return 0;
  const localMatch = value.match(
    /LOCAL\s*:\s*(\d{1,2}:\d{2}:\d{2}(?:[.,]\d{1,3})?|\d{1,2}:\d{2}(?:[.,]\d{1,3})?)/i
  );
  const localSec = localMatch ? parseVttTimestampToSeconds(localMatch[1]) ?? 0 : 0;
  return mpegtsTicks / 90000 - localSec;
}

export function shiftWebVttCues(cues, shiftSeconds = 0) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return [];
  }
  const shift = Number(shiftSeconds);
  if (!Number.isFinite(shift) || shift === 0) {
    return cues;
  }
  const shifted = [];
  for (const cue of cues) {
    const rawStart = Number(cue.startSeconds || 0) + shift;
    const rawEnd = Number(cue.endSeconds || 0) + shift;
    if (rawEnd <= 0) {
      continue;
    }
    const startSeconds = Math.max(0, Math.round(rawStart * 1000) / 1000);
    const endSeconds = Math.max(startSeconds + 0.05, Math.round(rawEnd * 1000) / 1000);
    shifted.push({
      ...cue,
      index: shifted.length,
      startSeconds,
      endSeconds,
    });
  }
  return shifted;
}

export function shiftWebVttText(vttText, shiftSeconds = 0) {
  const shift = Number(shiftSeconds);
  if (!Number.isFinite(shift) || shift === 0) {
    return vttText;
  }
  const cues = parseWebVttCues(vttText);
  return serializeWebVttCues(shiftWebVttCues(cues, shift));
}

export function deduplicateOverlappingCues(cues) {
  if (!Array.isArray(cues) || cues.length <= 1) {
    return Array.isArray(cues) ? cues : [];
  }
  const sorted = [...cues].sort(
    (a, b) => a.startSeconds - b.startSeconds || a.endSeconds - b.endSeconds
  );
  const deduped = [];
  for (const cue of sorted) {
    const normText = String(cue.text || '').replace(/\s+/g, ' ').trim().toLowerCase();
    if (!normText) continue;
    let merged = false;
    const checkStart = Math.max(0, deduped.length - 6);
    for (let i = deduped.length - 1; i >= checkStart; i -= 1) {
      const existing = deduped[i];
      if (
        existing._norm === normText &&
        cue.startSeconds <= existing.endSeconds + 0.25 &&
        cue.endSeconds >= existing.startSeconds - 0.25
      ) {
        existing.startSeconds = Math.min(existing.startSeconds, cue.startSeconds);
        existing.endSeconds = Math.max(existing.endSeconds, cue.endSeconds);
        if (!existing.speaker && cue.speaker) {
          copyCueSpeakerFields(existing, cue);
        }
        merged = true;
        break;
      }
    }
    if (!merged) {
      const entry = {
        startSeconds: cue.startSeconds,
        endSeconds: cue.endSeconds,
        text: cue.text,
        _norm: normText,
      };
      copyCueSpeakerFields(entry, cue);
      deduped.push(entry);
    }
  }
  return deduped.map((entry, idx) => {
    const out = {
      index: idx,
      startSeconds: entry.startSeconds,
      endSeconds: entry.endSeconds,
      text: entry.text,
    };
    copyCueSpeakerFields(out, entry);
    return out;
  });
}

export function serializeWebVttCues(cues) {
  if (!Array.isArray(cues) || cues.length === 0) {
    return 'WEBVTT\n\n';
  }
  const blocks = cues
    .filter((cue) => cue && typeof cue.text === 'string' && cue.text.trim())
    .map((cue) => {
      const start = formatVttTimestamp(cue.startSeconds);
      const end = formatVttTimestamp(cue.endSeconds);
      const voiceTag = formatVttVoiceTag(cue);
      const payload = voiceTag ? `<v ${voiceTag}>${cue.text.trim()}</v>` : cue.text.trim();
      return `${start} --> ${end}\n${payload}`;
    });
  return blocks.length > 0 ? `WEBVTT\n\n${blocks.join('\n\n')}\n` : 'WEBVTT\n\n';
}

function formatSrtTimestampFromVtt(rawTs) {
  const normalized = normalizeCueTimestamp(rawTs);
  return normalized ? normalized.replace('.', ',') : null;
}

export function convertWebVttToSrt(vttText) {
  if (typeof vttText !== 'string') {
    return '';
  }
  const normalized = vttText.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
  if (!normalized.trim()) {
    return '';
  }

  const lines = normalized.split('\n');
  const cues = [];
  let idx = 0;

  if (/^WEBVTT(?:\s|$)/i.test(lines[0].trim())) {
    idx = 1;
    while (idx < lines.length && lines[idx].trim() !== '' && !lines[idx].includes('-->')) {
      idx += 1;
    }
  }

  let inMetadataBlock = false;
  let currentCue = null;

  const flushCue = () => {
    if (!currentCue) return;
    const text = currentCue.lines.join('\n').trim();
    if (text) {
      cues.push({
        start: currentCue.start,
        end: currentCue.end,
        text,
      });
    }
    currentCue = null;
  };

  for (; idx < lines.length; idx += 1) {
    const rawLine = lines[idx];
    const trimmed = rawLine.trim();

    if (!trimmed) {
      flushCue();
      inMetadataBlock = false;
      continue;
    }

    if (!currentCue) {
      if (inMetadataBlock) {
        continue;
      }
      if (/^(?:NOTE|STYLE|REGION)(?:\s|$)/i.test(trimmed)) {
        inMetadataBlock = true;
        continue;
      }
      if (/^X-TIMESTAMP-MAP\s*=/i.test(trimmed)) {
        continue;
      }

      const arrowIdx = trimmed.indexOf('-->');
      if (arrowIdx > 0) {
        const startPart = formatSrtTimestampFromVtt(trimmed.slice(0, arrowIdx));
        const restPart = trimmed.slice(arrowIdx + 3).trim();
        const endToken = restPart.split(/\s+/)[0];
        const endPart = formatSrtTimestampFromVtt(endToken);
        if (startPart && endPart) {
          const startSec = parseVttTimestampToSeconds(startPart);
          const endSec = parseVttTimestampToSeconds(endPart);
          if (startSec !== null && endSec !== null && endSec > startSec) {
            currentCue = { start: startPart, end: endPart, lines: [] };
          }
        }
        continue;
      }

      continue;
    }

    const cleaned = rawLine
      .replace(/\{\\[^}]*\}/g, '')
      .replace(/<\/?v(?:\.[^\s>]+)*(?:\s+[^>]+)?>/gi, '')
      .replace(/[ \t]+$/g, '');
    if (cleaned.trim()) {
      currentCue.lines.push(cleaned);
    }
  }

  flushCue();

  if (cues.length === 0) {
    return '';
  }

  return `${cues
    .map((cue, cueIdx) => `${cueIdx + 1}\n${cue.start} --> ${cue.end}\n${cue.text}`)
    .join('\n\n')}\n`;
}

export function decodeSubtitleBuffer(buf, contentType = '') {
  if (!Buffer.isBuffer(buf) || buf.length === 0) {
    return '';
  }
  if (buf.length >= 3 && buf[0] === 0xef && buf[1] === 0xbb && buf[2] === 0xbf) {
    return new TextDecoder('utf-8').decode(buf.subarray(3));
  }
  if (buf.length >= 2 && buf[0] === 0xff && buf[1] === 0xfe) {
    return new TextDecoder('utf-16le').decode(buf.subarray(2));
  }
  if (buf.length >= 2 && buf[0] === 0xfe && buf[1] === 0xff) {
    return new TextDecoder('utf-16be').decode(buf.subarray(2));
  }

  try {
    return new TextDecoder('utf-8', { fatal: true }).decode(buf);
  } catch {
    // Non-UTF-8 payload; try declared charset or legacy encodings
  }

  const charsetMatch = String(contentType || '').match(/charset\s*=\s*["']?([^;"'\s]+)/i);
  const declaredCharset = charsetMatch ? charsetMatch[1].trim().toLowerCase() : '';
  if (declaredCharset && declaredCharset !== 'utf-8' && declaredCharset !== 'utf8') {
    try {
      return new TextDecoder(declaredCharset, { fatal: true }).decode(buf);
    } catch {
      try {
        return new TextDecoder(declaredCharset).decode(buf);
      } catch {
        // Unsupported charset label
      }
    }
  }

  let highBytes = 0;
  let consecutiveHighPairs = 0;
  for (let i = 0; i < buf.length; i += 1) {
    if (buf[i] >= 0x80) {
      highBytes += 1;
      if (i + 1 < buf.length && buf[i + 1] >= 0x80) {
        consecutiveHighPairs += 1;
        i += 1;
        highBytes += 1;
      }
    }
  }

  if (highBytes > 0 && (consecutiveHighPairs >= 4 || consecutiveHighPairs * 2 >= highBytes * 0.5)) {
    try {
      return new TextDecoder('gb18030', { fatal: true }).decode(buf);
    } catch {
      // Fall back to windows-1252 below
    }
  }

  return new TextDecoder('windows-1252').decode(buf);
}
