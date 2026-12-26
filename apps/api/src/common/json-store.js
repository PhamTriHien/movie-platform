import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import path from 'node:path';
import { logger } from './logger.js';

const RETRYABLE_FS_CODES = new Set(['EBUSY', 'EPERM', 'EACCES']);
const DEFAULT_READ_RETRY_DELAYS_MS = [40, 80, 160, 320];
const DEFAULT_RENAME_RETRY_DELAYS_MS = [40, 80, 160, 320, 640];

const pendingFlushers = new Set();

export async function flushAllJsonStores() {
  const tasks = Array.from(pendingFlushers, (flushFn) => flushFn());
  if (tasks.length === 0) {
    return;
  }
  await Promise.allSettled(tasks);
}

function sleep(ms) {
  return new Promise((resolve) => {
    setTimeout(resolve, ms);
  });
}

function isRetryableFsError(err) {
  return Boolean(err && typeof err.code === 'string' && RETRYABLE_FS_CODES.has(err.code));
}

function parseValidObjectJson(raw) {
  const parsed = JSON.parse(raw);
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    throw new SyntaxError('JSON store root must be an object');
  }
  return parsed;
}

async function statSignature(filePath, fsImpl) {
  if (typeof fsImpl.stat !== 'function') {
    return null;
  }
  try {
    const st = await fsImpl.stat(filePath, { bigint: true });
    return {
      size: st.size,
      mtime: st.mtimeNs ?? st.mtimeMs ?? 0,
      ctime: st.ctimeNs ?? st.ctimeMs ?? 0,
      ino: st.ino ?? 0,
    };
  } catch (err) {
    if (err?.code === 'ENOENT') {
      return 'ENOENT';
    }
    return null;
  }
}

function isSameStat(a, b) {
  if (!a || !b || a === 'ENOENT' || b === 'ENOENT') {
    return false;
  }
  return a.size === b.size && a.mtime === b.mtime && a.ctime === b.ctime && a.ino === b.ino;
}

async function readFileWithRetry(filePath, retryDelaysMs, fsImpl) {
  for (let attempt = 0; attempt <= retryDelaysMs.length; attempt += 1) {
    try {
      return await fsImpl.readFile(filePath, 'utf8');
    } catch (err) {
      if (err?.code === 'ENOENT') {
        return null;
      }
      if (isRetryableFsError(err) && attempt < retryDelaysMs.length) {
        await sleep(retryDelaysMs[attempt]);
        continue;
      }
      throw err;
    }
  }
  return null;
}

async function renameWithRetry(srcPath, destPath, retryDelaysMs, fsImpl) {
  for (let attempt = 0; attempt <= retryDelaysMs.length; attempt += 1) {
    try {
      await fsImpl.rename(srcPath, destPath);
      return;
    } catch (err) {
      if (isRetryableFsError(err) && attempt < retryDelaysMs.length) {
        await sleep(retryDelaysMs[attempt]);
        continue;
      }
      throw err;
    }
  }
}

async function writeAtomicFile(destPath, serialized, renameRetryDelaysMs, fsImpl) {
  const tempPath = `${destPath}.tmp.${process.pid}.${crypto.randomBytes(6).toString('hex')}`;
  let handle = null;
  try {
    handle = await fsImpl.open(tempPath, 'w');
    await handle.writeFile(serialized, 'utf8');
    await handle.sync();
    await handle.close();
    handle = null;
    await renameWithRetry(tempPath, destPath, renameRetryDelaysMs, fsImpl);
  } catch (err) {
    if (handle) {
      await handle.close().catch(() => {});
    }
    await fsImpl.unlink(tempPath).catch(() => {});
    throw err;
  }
}

async function backupCorruptFile(filePath, fsImpl) {
  const corruptPath = `${filePath}.corrupt.${Date.now()}.bak`;
  try {
    await fsImpl.copyFile(filePath, corruptPath);
    return corruptPath;
  } catch {
    try {
      await fsImpl.rename(filePath, corruptPath);
      return corruptPath;
    } catch {
      return null;
    }
  }
}

/**
 * Creates an atomic, queue-serialized JSON file store resolved lazily from `getFilePath`.
 */
export function createJsonStore(getFilePath, createEmptyState, options = {}) {
  const readRetryDelaysMs = Array.isArray(options.readRetryDelaysMs)
    ? options.readRetryDelaysMs
    : DEFAULT_READ_RETRY_DELAYS_MS;
  const renameRetryDelaysMs = Array.isArray(options.renameRetryDelaysMs)
    ? options.renameRetryDelaysMs
    : DEFAULT_RENAME_RETRY_DELAYS_MS;
  const debounceMs =
    Number.isFinite(options.debounceMs) && options.debounceMs > 0 ? options.debounceMs : 0;
  const fsImpl = options.fsImpl || fsp;

  let writeQueue = Promise.resolve();
  let cache = null;
  let pendingFilePath = null;
  let pendingSerialized = null;
  let debounceTimer = null;

  async function tryRecoverFromBackup(filePath) {
    const backupPath = `${filePath}.bak`;
    try {
      const rawBackup = await readFileWithRetry(backupPath, readRetryDelaysMs, fsImpl);
      if (rawBackup === null) {
        return null;
      }
      return parseValidObjectJson(rawBackup);
    } catch {
      return null;
    }
  }

  async function read() {
    const filePath = getFilePath();
    if (pendingSerialized !== null && pendingFilePath === filePath) {
      return parseValidObjectJson(pendingSerialized);
    }

    if (cache && cache.filePath === filePath) {
      const currentStat = await statSignature(filePath, fsImpl);
      if (currentStat === 'ENOENT') {
        cache = null;
        return createEmptyState();
      }
      if (isSameStat(cache.stat, currentStat)) {
        return parseValidObjectJson(cache.serialized);
      }
      cache = null;
    }

    const raw = await readFileWithRetry(filePath, readRetryDelaysMs, fsImpl);
    if (raw === null) {
      cache = null;
      return createEmptyState();
    }
    try {
      const parsed = parseValidObjectJson(raw);
      const currentStat = await statSignature(filePath, fsImpl);
      cache =
        currentStat && currentStat !== 'ENOENT'
          ? { filePath, serialized: raw, stat: currentStat }
          : null;
      return parsed;
    } catch (err) {
      if (!(err instanceof SyntaxError)) {
        throw err;
      }
      cache = null;
      const corruptBackupPath = await backupCorruptFile(filePath, fsImpl);
      const recovered = await tryRecoverFromBackup(filePath);
      logger.error('json_store_corrupt_file', {
        filePath,
        corruptBackupPath,
        recoveredFromBackup: Boolean(recovered),
        error: err.message,
      });
      return recovered || createEmptyState();
    }
  }

  async function writeSerialized(filePath, serialized) {
    const backupPath = `${filePath}.bak`;
    await fsImpl.mkdir(path.dirname(filePath), { recursive: true });

    await writeAtomicFile(filePath, serialized, renameRetryDelaysMs, fsImpl);
    const nextStat = await statSignature(filePath, fsImpl);
    cache =
      nextStat && nextStat !== 'ENOENT'
        ? { filePath, serialized, stat: nextStat }
        : null;

    try {
      await writeAtomicFile(backupPath, serialized, renameRetryDelaysMs, fsImpl);
    } catch (err) {
      logger.warn('json_store_backup_write_failed', {
        filePath: backupPath,
        error: err?.message || String(err),
      });
    }
  }

  async function flushPendingInsideQueue() {
    if (debounceTimer) {
      clearTimeout(debounceTimer);
      debounceTimer = null;
    }
    if (pendingSerialized === null || !pendingFilePath) {
      pendingFlushers.delete(flush);
      return;
    }
    const targetPath = pendingFilePath;
    const targetSerialized = pendingSerialized;
    await writeSerialized(targetPath, targetSerialized);
    if (pendingFilePath === targetPath && pendingSerialized === targetSerialized) {
      pendingFilePath = null;
      pendingSerialized = null;
      pendingFlushers.delete(flush);
    }
  }

  function flush() {
    if (debounceTimer) {
      clearTimeout(debounceTimer);
      debounceTimer = null;
    }
    const run = writeQueue.then(() => flushPendingInsideQueue());
    writeQueue = run.catch(() => {});
    return run;
  }

  function mutate(fn) {
    const run = writeQueue.then(async () => {
      const filePath = getFilePath();
      if (pendingSerialized !== null && pendingFilePath && pendingFilePath !== filePath) {
        await flushPendingInsideQueue();
      }
      const state = await read();
      const result = await fn(state);
      const serialized = JSON.stringify(state);
      if (debounceMs > 0) {
        pendingFilePath = filePath;
        pendingSerialized = serialized;
        cache = null;
        pendingFlushers.add(flush);
        if (debounceTimer) {
          clearTimeout(debounceTimer);
        }
        debounceTimer = setTimeout(() => {
          debounceTimer = null;
          void flush();
        }, debounceMs);
        debounceTimer.unref?.();
      } else {
        await writeSerialized(filePath, serialized);
      }
      return result;
    });
    writeQueue = run.catch(() => {});
    return run;
  }

  return { read, mutate, flush };
}
