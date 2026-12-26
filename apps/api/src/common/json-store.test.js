import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { createJsonStore, flushAllJsonStores } from './json-store.js';

function makeFsErr(code, message = code) {
  const err = new Error(message);
  err.code = code;
  return err;
}

test('json-store returns empty state on ENOENT, persists compact JSON with .bak, and reloads cleanly', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'json-store-basic-'));
  const filePath = path.join(tmpDir, 'nested', 'state.json');
  const store = createJsonStore(() => filePath, () => ({ version: 1, items: {} }));

  try {
    const initial = await store.read();
    assert.deepEqual(initial, { version: 1, items: {} });

    await store.mutate((state) => {
      state.items.a = { count: 42 };
      return 'saved';
    });

    const raw = await fs.readFile(filePath, 'utf8');
    assert.equal(raw.includes('\n'), false);
    assert.deepEqual(JSON.parse(raw), { version: 1, items: { a: { count: 42 } } });

    const bakRaw = await fs.readFile(`${filePath}.bak`, 'utf8');
    assert.deepEqual(JSON.parse(bakRaw), { version: 1, items: { a: { count: 42 } } });

    const reloaded = await store.read();
    assert.deepEqual(reloaded, { version: 1, items: { a: { count: 42 } } });
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('json-store retries transient EBUSY/EPERM reads and never overwrites persistently locked files', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'json-store-retry-'));
  const filePath = path.join(tmpDir, 'locked.json');
  await fs.writeFile(filePath, JSON.stringify({ ok: true, value: 99 }), 'utf8');

  let transientAttempts = 0;
  const transientFs = {
    ...fs,
    async readFile(target, enc) {
      transientAttempts += 1;
      if (transientAttempts <= 3) {
        throw makeFsErr(transientAttempts === 1 ? 'EBUSY' : transientAttempts === 2 ? 'EPERM' : 'EACCES');
      }
      return fs.readFile(target, enc);
    },
  };

  let alwaysLockedAttempts = 0;
  const lockedFs = {
    ...fs,
    async readFile() {
      alwaysLockedAttempts += 1;
      throw makeFsErr('EBUSY', 'file locked by antivirus');
    },
  };

  try {
    const store = createJsonStore(() => filePath, () => ({ ok: false }), {
      fsImpl: transientFs,
      readRetryDelaysMs: [1, 1, 1, 1],
    });
    const state = await store.read();
    assert.equal(transientAttempts, 4);
    assert.deepEqual(state, { ok: true, value: 99 });

    const lockedStore = createJsonStore(() => filePath, () => ({ ok: false }), {
      fsImpl: lockedFs,
      readRetryDelaysMs: [1, 1, 1, 1],
    });
    await assert.rejects(
      () =>
        lockedStore.mutate((s) => {
          s.mutated = true;
        }),
      (err) => err?.code === 'EBUSY'
    );
    assert.equal(alwaysLockedAttempts, 5);
    const untouched = JSON.parse(await fs.readFile(filePath, 'utf8'));
    assert.deepEqual(untouched, { ok: true, value: 99 });
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('json-store backs up corrupt JSON and recovers from .bak before falling back to empty state', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'json-store-corrupt-'));
  const filePath = path.join(tmpDir, 'corrupt.json');
  const prevLogLevel = process.env.LOG_LEVEL;
  process.env.LOG_LEVEL = 'silent';

  try {
    const store = createJsonStore(() => filePath, () => ({ empty: true }), {
      readRetryDelaysMs: [1, 1],
      renameRetryDelaysMs: [1, 1],
    });

    await store.mutate((state) => {
      state.empty = false;
      state.good = 'preserved';
    });

    await fs.writeFile(filePath, '{"broken": [1, 2', 'utf8');

    const recovered = await store.read();
    assert.deepEqual(recovered, { empty: false, good: 'preserved' });

    const entries = await fs.readdir(tmpDir);
    assert.ok(entries.some((name) => name.startsWith('corrupt.json.corrupt.') && name.endsWith('.bak')));

    await fs.unlink(`${filePath}.bak`);
    await fs.writeFile(filePath, '<<<invalid>>>', 'utf8');
    const fallback = await store.read();
    assert.deepEqual(fallback, { empty: true });
  } finally {
    if (prevLogLevel === undefined) {
      delete process.env.LOG_LEVEL;
    } else {
      process.env.LOG_LEVEL = prevLogLevel;
    }
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('json-store fsyncs writes, retries Windows rename locks up to 5 times, and cleans up orphaned temp files on failure', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'json-store-rename-'));
  const filePath = path.join(tmpDir, 'atomic.json');

  let syncCalls = 0;
  let renameAttempts = 0;
  const retryFs = {
    ...fs,
    async open(target, flags) {
      const handle = await fs.open(target, flags);
      const originalSync = handle.sync.bind(handle);
      handle.sync = async () => {
        syncCalls += 1;
        return originalSync();
      };
      return handle;
    },
    async rename(src, dest) {
      if (dest === filePath && renameAttempts < 4) {
        renameAttempts += 1;
        throw makeFsErr('EPERM');
      }
      return fs.rename(src, dest);
    },
  };

  let failRenameAttempts = 0;
  const failingRenameFs = {
    ...fs,
    async rename(src, dest) {
      if (dest === filePath) {
        failRenameAttempts += 1;
        throw makeFsErr('EBUSY');
      }
      return fs.rename(src, dest);
    },
  };

  try {
    const store = createJsonStore(() => filePath, () => ({ count: 0 }), {
      fsImpl: retryFs,
      renameRetryDelaysMs: [1, 1, 1, 1, 1],
    });
    await store.mutate((state) => {
      state.count = 7;
    });
    assert.equal(renameAttempts, 4);
    assert.ok(syncCalls >= 1);
    assert.deepEqual(JSON.parse(await fs.readFile(filePath, 'utf8')), { count: 7 });

    const failingStore = createJsonStore(() => filePath, () => ({ count: 0 }), {
      fsImpl: failingRenameFs,
      renameRetryDelaysMs: [1, 1, 1, 1, 1],
    });
    await assert.rejects(
      () =>
        failingStore.mutate((state) => {
          state.count = 999;
        }),
      (err) => err?.code === 'EBUSY'
    );
    assert.equal(failRenameAttempts, 6);

    const files = await fs.readdir(tmpDir);
    assert.equal(files.some((name) => name.includes('.tmp.')), false);
    assert.deepEqual(JSON.parse(await fs.readFile(filePath, 'utf8')), { count: 7 });
  } finally {
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});

test('json-store caches reads by file stat, invalidates on external edits, and flushes debounced writes via flushAllJsonStores', async () => {
  const tmpDir = await fs.mkdtemp(path.join(os.tmpdir(), 'json-store-cache-debounce-'));
  const filePath = path.join(tmpDir, 'cached.json');
  const debouncedPath = path.join(tmpDir, 'debounced.json');

  let readCalls = 0;
  const countingFs = {
    ...fs,
    async readFile(target, enc) {
      if (target === filePath) {
        readCalls += 1;
      }
      return fs.readFile(target, enc);
    },
  };

  try {
    const store = createJsonStore(() => filePath, () => ({ v: 0 }), { fsImpl: countingFs });
    await store.mutate((state) => {
      state.v = 1;
    });
    assert.equal(readCalls, 1);

    const cached1 = await store.read();
    const cached2 = await store.read();
    assert.deepEqual(cached1, { v: 1 });
    assert.deepEqual(cached2, { v: 1 });
    assert.equal(readCalls, 1);

    cached1.v = 999;
    assert.deepEqual(await store.read(), { v: 1 });

    await fs.writeFile(filePath, JSON.stringify({ v: 2, external: true }), 'utf8');
    const afterExternalEdit = await store.read();
    assert.deepEqual(afterExternalEdit, { v: 2, external: true });
    assert.equal(readCalls, 2);

    const debouncedStore = createJsonStore(() => debouncedPath, () => ({ count: 0 }), {
      debounceMs: 5000,
    });
    await debouncedStore.mutate((state) => {
      state.count = 1;
    });
    await debouncedStore.mutate((state) => {
      state.count = 2;
    });

    assert.deepEqual(await debouncedStore.read(), { count: 2 });
    await assert.rejects(() => fs.access(debouncedPath), (err) => err?.code === 'ENOENT');

    await flushAllJsonStores();
    assert.deepEqual(JSON.parse(await fs.readFile(debouncedPath, 'utf8')), { count: 2 });
  } finally {
    await flushAllJsonStores();
    await fs.rm(tmpDir, { recursive: true, force: true });
  }
});
