import fs from 'node:fs/promises';
import path from 'node:path';
import zlib from 'node:zlib';

const EOCD_SIGNATURE = 0x06054b50;
const CENTRAL_DIR_SIGNATURE = 0x02014b50;
const LOCAL_FILE_SIGNATURE = 0x04034b50;

function findEocdOffset(buffer) {
  const minOffset = Math.max(0, buffer.length - 65557);
  for (let offset = buffer.length - 22; offset >= minOffset; offset -= 1) {
    if (buffer.readUInt32LE(offset) === EOCD_SIGNATURE) {
      return offset;
    }
  }
  throw new Error('Invalid ZIP archive: End of Central Directory record not found');
}

function matchTargetName(entryName, targetList) {
  if (!targetList || targetList.length === 0) {
    return entryName;
  }
  const normalized = entryName.replace(/\\/g, '/');
  const baseName = path.posix.basename(normalized);
  for (const target of targetList) {
    const cleanTarget = String(target).replace(/\\/g, '/');
    if (normalized === cleanTarget || baseName === cleanTarget) {
      return target;
    }
  }
  return null;
}

export async function readZipEntries(zipPathOrBuffer, targetFileNames = null) {
  const buffer = Buffer.isBuffer(zipPathOrBuffer)
    ? zipPathOrBuffer
    : await fs.readFile(zipPathOrBuffer);

  const eocdOffset = findEocdOffset(buffer);
  const totalEntries = buffer.readUInt16LE(eocdOffset + 10);
  const centralDirSize = buffer.readUInt32LE(eocdOffset + 12);
  const centralDirOffset = buffer.readUInt32LE(eocdOffset + 16);

  if (centralDirOffset + centralDirSize > buffer.length) {
    throw new Error('Invalid ZIP archive: Central Directory exceeds file bounds');
  }

  const targets = Array.isArray(targetFileNames) ? targetFileNames : null;
  const entries = new Map();
  let cursor = centralDirOffset;

  for (let i = 0; i < totalEntries; i += 1) {
    if (cursor + 46 > buffer.length || buffer.readUInt32LE(cursor) !== CENTRAL_DIR_SIGNATURE) {
      throw new Error('Invalid ZIP archive: malformed Central Directory header');
    }

    const compressionMethod = buffer.readUInt16LE(cursor + 10);
    const compressedSize = buffer.readUInt32LE(cursor + 20);
    const fileNameLength = buffer.readUInt16LE(cursor + 28);
    const extraFieldLength = buffer.readUInt16LE(cursor + 30);
    const commentLength = buffer.readUInt16LE(cursor + 32);
    const localHeaderOffset = buffer.readUInt32LE(cursor + 42);

    const nameStart = cursor + 46;
    const entryName = buffer.toString('utf8', nameStart, nameStart + fileNameLength);
    cursor = nameStart + fileNameLength + extraFieldLength + commentLength;

    if (entryName.endsWith('/')) {
      continue;
    }

    const matchedKey = matchTargetName(entryName, targets);
    if (!matchedKey) {
      continue;
    }

    if (
      localHeaderOffset + 30 > buffer.length ||
      buffer.readUInt32LE(localHeaderOffset) !== LOCAL_FILE_SIGNATURE
    ) {
      throw new Error(`Invalid ZIP archive: malformed local header for ${entryName}`);
    }

    const localFileNameLength = buffer.readUInt16LE(localHeaderOffset + 26);
    const localExtraLength = buffer.readUInt16LE(localHeaderOffset + 28);
    const dataStart = localHeaderOffset + 30 + localFileNameLength + localExtraLength;
    const dataEnd = dataStart + compressedSize;

    if (dataEnd > buffer.length) {
      throw new Error(`Invalid ZIP archive: entry data out of bounds for ${entryName}`);
    }

    const compressedSlice = buffer.subarray(dataStart, dataEnd);
    let content;
    if (compressionMethod === 0) {
      content = Buffer.from(compressedSlice);
    } else if (compressionMethod === 8) {
      content = zlib.inflateRawSync(compressedSlice);
    } else {
      throw new Error(`Unsupported ZIP compression method ${compressionMethod} for ${entryName}`);
    }

    entries.set(matchedKey, content);
  }

  return entries;
}
