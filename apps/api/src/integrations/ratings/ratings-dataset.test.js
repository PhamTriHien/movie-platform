import assert from 'node:assert/strict';
import dns from 'node:dns/promises';
import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import zlib from 'node:zlib';
import { env } from '../../config/env.js';
import {
  buildMovieLensIndexFromZip,
  getRatingsDatasetsStats,
  loadImdbDatasetFromFile,
  loadMovieLensIndexFromDisk,
  lookupCinemetaRating,
  lookupImdbRating,
  lookupMovieLensRating,
  resetRatingsDatasetsForTests,
} from './ratings-dataset.service.js';
import { readZipEntries } from './zip-reader.js';

function buildZipBuffer(files) {
  const localParts = [];
  const centralParts = [];
  let offset = 0;

  for (const file of files) {
    const nameBuf = Buffer.from(file.name, 'utf8');
    const rawBuf = Buffer.from(file.content, 'utf8');
    const method = file.compress ? 8 : 0;
    const payloadBuf = file.compress ? zlib.deflateRawSync(rawBuf) : rawBuf;

    const localHeader = Buffer.alloc(30);
    localHeader.writeUInt32LE(0x04034b50, 0);
    localHeader.writeUInt16LE(20, 4);
    localHeader.writeUInt16LE(0, 6);
    localHeader.writeUInt16LE(method, 8);
    localHeader.writeUInt32LE(payloadBuf.length, 18);
    localHeader.writeUInt32LE(rawBuf.length, 22);
    localHeader.writeUInt16LE(nameBuf.length, 26);
    localHeader.writeUInt16LE(0, 28);

    localParts.push(localHeader, nameBuf, payloadBuf);

    const centralHeader = Buffer.alloc(46);
    centralHeader.writeUInt32LE(0x02014b50, 0);
    centralHeader.writeUInt16LE(20, 4);
    centralHeader.writeUInt16LE(20, 6);
    centralHeader.writeUInt16LE(0, 8);
    centralHeader.writeUInt16LE(method, 10);
    centralHeader.writeUInt32LE(payloadBuf.length, 20);
    centralHeader.writeUInt32LE(rawBuf.length, 24);
    centralHeader.writeUInt16LE(nameBuf.length, 28);
    centralHeader.writeUInt16LE(0, 30);
    centralHeader.writeUInt16LE(0, 32);
    centralHeader.writeUInt32LE(offset, 42);

    centralParts.push(centralHeader, nameBuf);
    offset += localHeader.length + nameBuf.length + payloadBuf.length;
  }

  const centralDirBuf = Buffer.concat(centralParts);
  const eocd = Buffer.alloc(22);
  eocd.writeUInt32LE(0x06054b50, 0);
  eocd.writeUInt16LE(files.length, 8);
  eocd.writeUInt16LE(files.length, 10);
  eocd.writeUInt32LE(centralDirBuf.length, 12);
  eocd.writeUInt32LE(offset, 16);

  return Buffer.concat([...localParts, centralDirBuf, eocd]);
}

test('zip-reader extracts stored and deflated entries and ratings-dataset parses IMDb & MovieLens locally', async () => {
  const originalDataDir = env.dataDir;
  const originalFetch = globalThis.fetch;
  const originalLookup = dns.lookup;
  const tempDir = await fs.mkdtemp(path.join(os.tmpdir(), 'ratings-test-'));
  env.dataDir = tempDir;
  resetRatingsDatasetsForTests();

  try {
    const datasetsDir = path.join(tempDir, 'datasets');
    await fs.mkdir(datasetsDir, { recursive: true });

    const tsvContent = [
      'tconst\taverageRating\tnumVotes',
      'tt0111161\t9.3\t2900000',
      'tt0133093\t8.7\t2050000',
    ].join('\n');
    const imdbPath = path.join(datasetsDir, 'imdb.title.ratings.tsv.gz');
    await fs.writeFile(imdbPath, zlib.gzipSync(Buffer.from(tsvContent, 'utf8')));

    const zipBuf = buildZipBuffer([
      {
        name: 'ml-latest-small/links.csv',
        compress: false,
        content: 'movieId,imdbId,tmdbId\n1,0111161,278\n2,0133093,603\n',
      },
      {
        name: 'ml-latest-small/ratings.csv',
        compress: true,
        content: [
          'userId,movieId,rating,timestamp',
          '1,1,5.0,100',
          '2,1,4.5,101',
          '3,1,4.0,102',
          '1,2,3.5,103',
        ].join('\n'),
      },
      {
        name: 'ml-latest-small/tags.csv',
        compress: true,
        content: [
          'userId,movieId,tag,timestamp',
          '1,1,"Prison, Drama",100',
          '2,1,Classic,101',
          '3,1,classic,102',
          '4,1,Hope,103',
        ].join('\n'),
      },
    ]);

    const entries = await readZipEntries(zipBuf, ['links.csv', 'ratings.csv', 'tags.csv']);
    assert.equal(entries.size, 3);

    const zipPath = path.join(datasetsDir, 'ml-latest-small.zip');
    const indexPath = path.join(datasetsDir, 'movielens-index.json');
    await fs.writeFile(zipPath, zipBuf);

    const imdbCount = await loadImdbDatasetFromFile(imdbPath);
    assert.equal(imdbCount, 2);
    assert.deepEqual(lookupImdbRating('tt0111161'), {
      imdbId: 'tt0111161',
      rating: 9.3,
      votes: 2900000,
    });

    await buildMovieLensIndexFromZip(zipPath, indexPath);
    resetRatingsDatasetsForTests();
    await loadImdbDatasetFromFile(imdbPath);
    await loadMovieLensIndexFromDisk(indexPath, zipPath);

    const mlByImdb = lookupMovieLensRating({ imdbId: 'tt0111161' });
    assert.ok(mlByImdb);
    assert.equal(mlByImdb.rating, 4.5);
    assert.equal(mlByImdb.scale, 5);
    assert.equal(mlByImdb.votes, 3);
    assert.deepEqual(mlByImdb.histogram, { 1: 0, 2: 0, 3: 0, 4: 1, 5: 2 });
    assert.equal(mlByImdb.tags[0], 'classic');
    assert.ok(mlByImdb.tags.includes('prison, drama'));

    const mlByTmdb = lookupMovieLensRating({ tmdbId: '603' });
    assert.ok(mlByTmdb);
    assert.equal(mlByTmdb.rating, 3.5);

    const stats = getRatingsDatasetsStats();
    assert.equal(stats.imdb.loaded, true);
    assert.equal(stats.imdb.count, 2);
    assert.equal(stats.movielens.loaded, true);
    assert.equal(stats.movielens.moviesCount, 2);
    assert.equal(stats.movielens.ratingsCount, 4);

    dns.lookup = async () => [{ address: '93.184.216.34', family: 4 }];
    globalThis.fetch = async () =>
      new Response(JSON.stringify({ meta: { imdbRating: '8.4' } }), {
        status: 200,
        headers: { 'content-type': 'application/json' },
      });

    const cinemeta = await lookupCinemetaRating('tt9999999');
    assert.deepEqual(cinemeta, { imdbId: 'tt9999999', rating: 8.4, votes: null });
  } finally {
    resetRatingsDatasetsForTests();
    dns.lookup = originalLookup;
    globalThis.fetch = originalFetch;
    env.dataDir = originalDataDir;
    await fs.rm(tempDir, { recursive: true, force: true });
  }
});
