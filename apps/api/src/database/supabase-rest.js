import { HttpError } from '../common/errors.js';
import { env } from '../config/env.js';

export function isSupabaseRestEnabled() {
  return Boolean(
    !env.hasDatabaseUrl &&
      env.supabaseRestEnabled &&
      env.supabaseUrl &&
      env.supabasePublishableKey
  );
}

function buildSearchParams(query) {
  if (!query) {
    return '';
  }
  if (query instanceof URLSearchParams) {
    const str = query.toString();
    return str ? `?${str}` : '';
  }
  const params = new URLSearchParams();
  if (Array.isArray(query)) {
    for (const entry of query) {
      if (Array.isArray(entry) && entry.length >= 2 && entry[1] !== undefined && entry[1] !== null) {
        params.append(String(entry[0]), String(entry[1]));
      }
    }
  } else if (typeof query === 'object') {
    for (const [key, value] of Object.entries(query)) {
      if (value === undefined || value === null) {
        continue;
      }
      if (Array.isArray(value)) {
        for (const item of value) {
          if (item !== undefined && item !== null) {
            params.append(key, String(item));
          }
        }
      } else {
        params.append(key, String(value));
      }
    }
  }
  const str = params.toString();
  return str ? `?${str}` : '';
}

function parseInsufficientCoinsError(message) {
  const twoPart = message.match(/INSUFFICIENT_COINS:(\d+):(\d+)/);
  if (twoPart) {
    return {
      requiredCoins: Number(twoPart[1]),
      currentBalance: Number(twoPart[2]),
    };
  }
  const onePart = message.match(/INSUFFICIENT_COINS:(\d+)/);
  if (onePart) {
    return {
      requiredCoins: 20,
      currentBalance: Number(onePart[1]),
    };
  }
  return {};
}

function mapSupabaseRestError(status, parsedBody, rawText) {
  const code = typeof parsedBody?.code === 'string' ? parsedBody.code : '';
  const message =
    typeof parsedBody?.message === 'string'
      ? parsedBody.message
      : typeof parsedBody?.error_description === 'string'
        ? parsedBody.error_description
        : rawText || `HTTP ${status}`;

  if (code === 'PGRST106' || /schema must be one of|accept-profile/i.test(message)) {
    return new HttpError(
      503,
      `Supabase PostgREST schema "movie" is not exposed (${code || status}): ${message}`,
      'Service Unavailable'
    );
  }

  if (message.includes('ALREADY_CHECKED_IN')) {
    return new HttpError(409, 'Hôm nay bạn đã điểm danh nhận xu rồi.', 'Conflict', {
      code: 'ALREADY_CHECKED_IN',
    });
  }
  if (message.includes('DAILY_AD_LIMIT_REACHED')) {
    return new HttpError(429, 'Bạn đã đạt giới hạn nhận xu từ quảng cáo hôm nay.', 'Too Many Requests', {
      code: 'DAILY_AD_LIMIT_REACHED',
    });
  }
  if (message.includes('AD_TOKEN_NOT_FOUND')) {
    return new HttpError(404, 'Ad reward session not found', 'Not Found', {
      code: 'AD_TOKEN_NOT_FOUND',
    });
  }
  if (message.includes('AD_TOKEN_ALREADY_COMPLETED')) {
    return new HttpError(409, 'Phiên quảng cáo đã được xác nhận trước đó.', 'Conflict', {
      code: 'AD_TOKEN_ALREADY_COMPLETED',
    });
  }
  if (message.includes('AD_TOKEN_EXPIRED')) {
    return new HttpError(400, 'Phiên quảng cáo đã hết hạn.', 'Bad Request', {
      code: 'AD_TOKEN_EXPIRED',
    });
  }
  if (message.includes('AD_WATCH_TOO_SHORT')) {
    return new HttpError(400, 'Vui lòng xem đủ thời lượng quảng cáo để nhận xu.', 'Bad Request', {
      code: 'AD_WATCH_TOO_SHORT',
    });
  }
  if (message.includes('EPISODE_ID_REQUIRED')) {
    return new HttpError(400, 'episodeId is required', 'Bad Request');
  }
  if (message.includes('INSUFFICIENT_COINS')) {
    const details = parseInsufficientCoinsError(message);
    return new HttpError(402, 'Số dư xu không đủ.', 'Payment Required', {
      code: 'INSUFFICIENT_COINS',
      ...details,
    });
  }
  if (message.includes('REWARD_NOT_FOUND')) {
    return new HttpError(404, 'Phần thưởng không tồn tại hoặc đã ngừng áp dụng.', 'Not Found');
  }
  if (message.includes('AUTH_REQUIRED_FOR_VIP')) {
    return new HttpError(401, 'Vui lòng đăng nhập tài khoản để đổi ngày Premium.', 'Unauthorized');
  }
  if (message.includes('AUTH_REQUIRED')) {
    return new HttpError(401, 'Authentication required', 'Unauthorized');
  }
  if (message.includes('ACTOR_REQUIRED')) {
    return new HttpError(400, 'Authentication or x-device-fingerprint is required', 'Bad Request');
  }
  if (message.includes('PLAN_NOT_FOUND')) {
    return new HttpError(404, 'Subscription plan not found', 'Not Found');
  }
  if (message.includes('INVALID_TELEMETRY_EVENT')) {
    return new HttpError(400, 'Invalid telemetry eventType', 'Bad Request');
  }
  if (message.includes('INVALID_AD_EVENT')) {
    return new HttpError(400, 'Invalid ad eventType', 'Bad Request');
  }
  if (message.includes('VOUCHER_CODE_REQUIRED')) {
    return new HttpError(400, 'voucherCode is required', 'Bad Request');
  }
  if (message.includes('VOUCHER_NOT_FOUND')) {
    return new HttpError(404, 'Voucher not found', 'Not Found');
  }
  if (message.includes('VOUCHER_EXPIRED')) {
    return new HttpError(400, 'Voucher has expired', 'Bad Request');
  }
  if (message.includes('VOUCHER_MAX_USES')) {
    return new HttpError(400, 'Voucher usage limit reached', 'Bad Request');
  }
  if (message.includes('VOUCHER_MIN_AMOUNT')) {
    const minMatch = message.match(/VOUCHER_MIN_AMOUNT:(\d+)/);
    return new HttpError(
      400,
      minMatch ? `Minimum order amount for this voucher is ${minMatch[1]} VND` : 'Minimum order amount not met',
      'Bad Request'
    );
  }
  if (message.includes('VOUCHER_NOT_APPLICABLE_TO_PLAN')) {
    return new HttpError(400, 'Voucher does not apply to this plan', 'Bad Request');
  }
  if (message.includes('REFERRAL_CODE_REQUIRED')) {
    return new HttpError(400, 'Referral code is required', 'Bad Request');
  }
  if (message.includes('REFERRAL_NOT_FOUND')) {
    return new HttpError(404, 'Referral code not found', 'Not Found');
  }
  if (message.includes('SELF_REFERRAL_NOT_ALLOWED')) {
    return new HttpError(400, 'You cannot redeem your own referral code', 'Bad Request');
  }
  if (message.includes('REFERRAL_ALREADY_REDEEMED')) {
    return new HttpError(409, 'You have already redeemed a referral code', 'Conflict');
  }

  if (status === 401 || code === 'PGRST301') {
    return new HttpError(401, message, 'Unauthorized');
  }
  if (status === 403 || code === '42501') {
    return new HttpError(403, message, 'Forbidden');
  }
  if (status === 404 || code === 'PGRST116') {
    return new HttpError(404, message, 'Not Found');
  }
  if (status === 409 || code === '23505') {
    return new HttpError(409, message, 'Conflict');
  }
  if (status === 400 || code === '22P02' || code === '23502' || code === '23514') {
    return new HttpError(400, message, 'Bad Request');
  }
  if (status >= 500) {
    return new HttpError(502, `Supabase REST error (${status}): ${message}`, 'Bad Gateway');
  }
  return new HttpError(status, message);
}

export async function supabaseRestRequest(
  resourcePath,
  {
    method = 'GET',
    query = null,
    body = null,
    accessToken = null,
    prefer = null,
    headers: extraHeaders = {},
  } = {}
) {
  if (!env.supabaseUrl || !env.supabasePublishableKey) {
    throw new HttpError(
      503,
      'Supabase REST configuration is missing (SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY are required)',
      'Service Unavailable'
    );
  }

  const cleanPath = String(resourcePath || '').replace(/^\/+/, '');
  const endpoint = `${env.supabaseUrl}/rest/v1/${cleanPath}${buildSearchParams(query)}`;
  const headers = {
    apikey: env.supabasePublishableKey,
    Authorization: `Bearer ${accessToken || env.supabasePublishableKey}`,
    'Accept-Profile': 'movie',
    'Content-Profile': 'movie',
    Accept: 'application/json',
    ...extraHeaders,
  };

  if (body !== null && body !== undefined) {
    headers['Content-Type'] = 'application/json';
  }
  if (prefer) {
    headers.Prefer = prefer;
  }

  let response;
  try {
    response = await fetch(endpoint, {
      method,
      headers,
      body: body !== null && body !== undefined ? JSON.stringify(body) : undefined,
      signal: AbortSignal.timeout(10000),
    });
  } catch (err) {
    throw new HttpError(
      503,
      `Unable to reach Supabase REST endpoint: ${err?.message || 'network error'}`,
      'Service Unavailable'
    );
  }

  const rawText = await response.text();
  let parsedBody = null;
  if (rawText) {
    try {
      parsedBody = JSON.parse(rawText);
    } catch {
      parsedBody = null;
    }
  }

  if (!response.ok) {
    throw mapSupabaseRestError(response.status, parsedBody, rawText);
  }

  return parsedBody;
}

export async function supabaseRpc(fnName, params = {}, { accessToken = null } = {}) {
  const cleanFn = String(fnName || '').replace(/^\/+/, '');
  return supabaseRestRequest(`rpc/${cleanFn}`, {
    method: 'POST',
    body: params && typeof params === 'object' ? params : {},
    accessToken,
  });
}
