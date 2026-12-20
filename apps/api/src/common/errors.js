const STATUS_NAMES = {
  400: 'Bad Request',
  401: 'Unauthorized',
  402: 'Payment Required',
  403: 'Forbidden',
  404: 'Not Found',
  409: 'Conflict',
  422: 'Unprocessable Entity',
  429: 'Too Many Requests',
  500: 'Internal Server Error',
  502: 'Bad Gateway',
  503: 'Service Unavailable',
};

export class HttpError extends Error {
  constructor(statusCode, message, error, details = null) {
    super(message);
    this.name = 'HttpError';
    this.statusCode = statusCode;
    this.error = error || STATUS_NAMES[statusCode] || 'Error';
    this.details = details && typeof details === 'object' ? details : null;
  }
}

const UPSTREAM_ERROR_RE =
  /(?:_BASE_URL|_API_URL|not found on\s+\S|returned HTTP\s+\d|request failed:|No playable.*(?:on|for)\s+\S|Unsupported\s+\S+\s+source:|Unable to load live catalog from)/i;

function sanitizePublicErrorMessage(statusCode, message) {
  const raw = typeof message === 'string' ? message : String(message ?? '');
  if (![400, 404, 502, 503].includes(statusCode) || !UPSTREAM_ERROR_RE.test(raw)) {
    return raw;
  }
  if (statusCode === 502 || statusCode === 503) {
    console.warn(`[http ${statusCode}] ${raw}`);
    return 'Tạm thời không thể tải dữ liệu phim. Vui lòng thử lại sau.';
  }
  if (statusCode === 404) {
    return 'Không tìm thấy phim hoặc nội dung hiện không khả dụng.';
  }
  return 'Tham số yêu cầu không hợp lệ.';
}

export function notFoundHandler(req, _res, next) {
  next(new HttpError(404, `Route ${req.method} ${req.originalUrl} not found`, 'Not Found'));
}

export function errorHandler(err, _req, res, next) {
  if (res.headersSent) {
    return next(err);
  }

  if (err instanceof HttpError) {
    return res.status(err.statusCode).json({
      statusCode: err.statusCode,
      message: sanitizePublicErrorMessage(err.statusCode, err.message),
      error: err.error,
      ...(err.details?.code ? { code: err.details.code } : {}),
      ...(err.details ? { details: err.details } : {}),
    });
  }

  if (err && err.type === 'entity.parse.failed') {
    return res.status(400).json({
      statusCode: 400,
      message: 'Invalid JSON request body',
      error: 'Bad Request',
    });
  }

  if (err && err.code === '22P02') {
    return res.status(400).json({
      statusCode: 400,
      message: 'Malformed identifier or input parameter',
      error: 'Bad Request',
    });
  }

  console.error(err);
  return res.status(500).json({
    statusCode: 500,
    message: 'Internal server error',
    error: 'Internal Server Error',
  });
}
