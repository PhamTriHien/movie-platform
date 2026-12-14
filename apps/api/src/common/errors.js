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
      message: err.message,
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
