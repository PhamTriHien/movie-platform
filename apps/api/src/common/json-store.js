import crypto from 'node:crypto';
import fs from 'node:fs';
import fsp from 'node:fs/promises';
import path from 'node:path';

/**
 * Creates an atomic, queue-serialized JSON file store resolved lazily from `getFilePath`.
 */
export function createJsonStore(getFilePath, createEmptyState) {
  let writeQueue = Promise.resolve();

  async function read() {
    const filePath = getFilePath();
    if (!fs.existsSync(filePath)) {
      return createEmptyState();
    }
    try {
      const raw = await fsp.readFile(filePath, 'utf8');
      const parsed = JSON.parse(raw);
      return parsed && typeof parsed === 'object' ? parsed : createEmptyState();
    } catch {
      return createEmptyState();
    }
  }

  async function write(state) {
    const filePath = getFilePath();
    await fsp.mkdir(path.dirname(filePath), { recursive: true });
    const tempPath = `${filePath}.${process.pid}.${Date.now()}.${crypto.randomUUID()}.tmp`;
    await fsp.writeFile(tempPath, JSON.stringify(state, null, 2), 'utf8');
    await fsp.rename(tempPath, filePath);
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
