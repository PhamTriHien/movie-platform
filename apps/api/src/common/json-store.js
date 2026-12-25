import crypto from 'node:crypto';
import fsp from 'node:fs/promises';
import path from 'node:path';
import { logger } from './logger.js';

const RETRYABLE_FS_CODES = new Set(['EBUSY', 'EPERM', 'EACCES']);
const DEFAULT_READ_RETRY_DELAYS_MS = [40, 80, 160, 320];
const DEFAULT_RENAME_RETRY_DELAYS_MS = [40, 80, 160, 320, 640];

function sleep(ms) {
  return new Promise((resolve) => {
    const timer = setTimeout(resolve, ms);
    timer.unref?.();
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
  const fsImpl = options.fsImpl || fsp;
  let writeQueue = Promise.resolve();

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
    const raw = await readFileWithRetry(filePath, readRetryDelaysMs, fsImpl);
    if (raw === null) {
      return createEmptyState();
    }
    try {
      return parseValidObjectJson(raw);
    } catch (err) {
      if (!(err instanceof SyntaxError)) {
        throw err;
      }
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

  async function write(state) {
    const filePath = getFilePath();
    const backupPath = `${filePath}.bak`;
    await fsImpl.mkdir(path.dirname(filePath), { recursive: true });

    try {
      const existingRaw = await readFileWithRetry(filePath, readRetryDelaysMs, fsImpl);
      if (existingRaw !== null) {
        parseValidObjectJson(existingRaw);
        await writeAtomicFile(backupPath, existingRaw, renameRetryDelaysMs, fsImpl);
      }
    } catch {
      // Keep any previous valid .bak intact if existing file is absent or corrupt
    }

    const serialized = JSON.stringify(state);
    await writeAtomicFile(filePath, serialized, renameRetryDelaysMs, fsImpl);

    try {
      await writeAtomicFile(backupPath, serialized, renameRetryDelaysMs, fsImpl);
    } catch (err) {
      logger.warn('json_store_backup_write_failed', {
        filePath: backupPath,
        error: err?.message || String(err),
      });
    }
  }

  function mutate(fn) {
    const run = writeQueue.then(async () => {
      const state = await read();
      const result = await fn(state);
      await write(state);
      return result;
    });
    writeQueue = run.catch(() => {});
    return run;
  }

  return { read, mutate };
}
