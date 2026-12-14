import { HttpError } from './errors.js';

const BLOCKED_TERMS_RE =
  /\b(duma|ditme|dit\s*me|clgt|vkl|dmcs|fuck\s*you|son\s*of\s*a\s*bitch|scam\s*link|bet88|kubet|8xbet|hi88)\b/gi;
const URL_RE = /https?:\/\/[^\s]+/gi;
const EXCESSIVE_REPEAT_RE = /(.)\1{14,}/;

export function validateAndSanitizeUserText(
  rawText,
  { fieldName = 'text', minLength = 1, maxLength = 1000, allowEmpty = false } = {}
) {
  const trimmed = typeof rawText === 'string' ? rawText.trim() : '';

  if (!trimmed) {
    if (allowEmpty) return '';
    throw new HttpError(400, `${fieldName} is required`, 'Bad Request');
  }

  if (trimmed.length < minLength || trimmed.length > maxLength) {
    throw new HttpError(
      400,
      `${fieldName} must be between ${minLength} and ${maxLength} characters`,
      'Bad Request'
    );
  }

  if (EXCESSIVE_REPEAT_RE.test(trimmed)) {
    throw new HttpError(400, `${fieldName} appears to contain spam repetition`, 'Bad Request');
  }

  const urls = trimmed.match(URL_RE) || [];
  if (urls.length > 2) {
    throw new HttpError(400, `${fieldName} contains too many external links`, 'Bad Request');
  }

  return trimmed.replace(BLOCKED_TERMS_RE, (match) => '*'.repeat(Math.min(match.length, 6)));
}
