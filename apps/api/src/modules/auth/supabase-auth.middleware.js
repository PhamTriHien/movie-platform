import { createRemoteJWKSet, jwtVerify } from 'jose';
import { HttpError } from '../../common/errors.js';
import { env, requireSupabaseUrl } from '../../config/env.js';
import { query } from '../../database/db.js';
import { isSupabaseRestEnabled, supabaseRestRequest, supabaseRpc } from '../../database/supabase-rest.js';
import { getLocalProfileOverride } from './auth.service.js';

let cachedJwksUrl = '';
let cachedJwks = null;

function getJwks() {
  const supabaseUrl = requireSupabaseUrl();
  const jwksUrl = `${supabaseUrl}/auth/v1/.well-known/jwks.json`;
  if (!cachedJwks || cachedJwksUrl !== jwksUrl) {
    cachedJwksUrl = jwksUrl;
    cachedJwks = createRemoteJWKSet(new URL(jwksUrl));
  }
  return { jwks: cachedJwks, issuer: `${supabaseUrl}/auth/v1` };
}

function extractToken(req) {
  const authHeader = req.headers.authorization;
  if (typeof authHeader === 'string' && authHeader.toLowerCase().startsWith('bearer ')) {
    const token = authHeader.slice(7).trim();
    if (token) return token;
  }
  const cookieToken = req.cookies?.movie_access_token;
  if (typeof cookieToken === 'string' && cookieToken.trim()) {
    return cookieToken.trim();
  }
  return null;
}

export async function verifyAndLoadUser(token) {
  const { jwks, issuer } = getJwks();
  let verified;
  try {
    verified = await jwtVerify(token, jwks, {
      issuer,
      audience: env.supabaseJwtAud,
    });
  } catch {
    throw new HttpError(401, 'Invalid or expired authentication token', 'Unauthorized');
  }

  const payload = verified.payload;
  const userId = typeof payload.sub === 'string' ? payload.sub : '';
  if (!userId) {
    throw new HttpError(401, 'Authentication token missing subject', 'Unauthorized');
  }

  const email = typeof payload.email === 'string' ? payload.email : null;
  const userMeta = payload.user_metadata && typeof payload.user_metadata === 'object' ? payload.user_metadata : {};
  const displayName =
    typeof userMeta.display_name === 'string' && userMeta.display_name.trim()
      ? userMeta.display_name.trim()
      : typeof userMeta.full_name === 'string' && userMeta.full_name.trim()
        ? userMeta.full_name.trim()
        : typeof userMeta.name === 'string' && userMeta.name.trim()
          ? userMeta.name.trim()
          : null;
  const avatarUrl = typeof userMeta.avatar_url === 'string' ? userMeta.avatar_url : null;
  const appMeta = payload.app_metadata && typeof payload.app_metadata === 'object' ? payload.app_metadata : {};
  const jwtRole = appMeta.role === 'admin' ? 'admin' : 'viewer';

  if (!env.hasDatabaseUrl) {
    if (isSupabaseRestEnabled()) {
      const existingRows = await supabaseRestRequest('profiles', {
        method: 'GET',
        query: {
          id: `eq.${userId}`,
          select: 'id,display_name,avatar_url,role',
          limit: '1',
        },
        accessToken: token,
      });
      let profile = Array.isArray(existingRows) ? existingRows[0] : existingRows;
      if (!profile) {
        profile = await supabaseRpc(
          'rpc_upsert_own_profile',
          {
            p_display_name: displayName,
            p_avatar_url: avatarUrl,
          },
          { accessToken: token }
        );
      }
      return {
        id: userId,
        email,
        displayName: profile?.display_name ?? displayName,
        avatarUrl: profile?.avatar_url ?? avatarUrl,
        role: profile?.role ?? jwtRole,
      };
    }

    const override = await getLocalProfileOverride(userId);
    return {
      id: userId,
      email,
      displayName: override ? override.displayName : displayName,
      avatarUrl: override ? override.avatarUrl : avatarUrl,
      role: override?.role ?? jwtRole,
    };
  }

  await query(
    `INSERT INTO movie.profiles (id, display_name, avatar_url)
     VALUES ($1, $2, $3)
     ON CONFLICT (id) DO NOTHING`,
    [userId, displayName, avatarUrl]
  );

  const profileResult = await query(
    `SELECT id, display_name, avatar_url, role
     FROM movie.profiles
     WHERE id = $1`,
    [userId]
  );

  const profile = profileResult.rows[0];
  return {
    id: userId,
    email,
    displayName: profile?.display_name ?? displayName,
    avatarUrl: profile?.avatar_url ?? avatarUrl,
    role: profile?.role ?? 'viewer',
  };
}

export async function requireAuth(req, _res, next) {
  const token = extractToken(req);
  if (!token) {
    return next(new HttpError(401, 'Authentication required', 'Unauthorized'));
  }
  req.user = await verifyAndLoadUser(token);
  req.accessToken = token;
  return next();
}

export async function optionalAuth(req, _res, next) {
  const token = extractToken(req);
  if (!token) {
    req.user = null;
    req.accessToken = null;
    return next();
  }
  try {
    req.user = await verifyAndLoadUser(token);
    req.accessToken = token;
  } catch (err) {
    if (err instanceof HttpError && err.statusCode === 503) {
      return next(err);
    }
    req.user = null;
    req.accessToken = null;
  }
  return next();
}
