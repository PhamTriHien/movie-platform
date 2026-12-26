import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const apiRoot = path.resolve(__dirname, '..');
const srcRoot = path.join(apiRoot, 'src');

function collectTestFiles(dir, out = []) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const fullPath = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      collectTestFiles(fullPath, out);
    } else if (entry.isFile() && entry.name.endsWith('.test.js')) {
      const relPath = path.relative(apiRoot, fullPath).split(path.sep).join('/');
      out.push(relPath);
    }
  }
  return out;
}

const cliArgs = process.argv.slice(2);
const explicitFiles = cliArgs.filter((arg) => !arg.startsWith('-') && arg.endsWith('.test.js'));
const flagArgs = cliArgs.filter((arg) => arg.startsWith('-') || !arg.endsWith('.test.js'));

const testFiles =
  explicitFiles.length > 0
    ? explicitFiles
    : collectTestFiles(srcRoot).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

if (testFiles.length === 0) {
  console.error('No test files discovered under apps/api/src.');
  process.exit(1);
}

const result = spawnSync(process.execPath, ['--test', ...flagArgs, ...testFiles], {
  cwd: apiRoot,
  stdio: 'inherit',
});

if (result.error) {
  console.error(result.error);
  process.exit(1);
}
if (result.signal) {
  process.kill(process.pid, result.signal);
}
process.exit(result.status ?? 1);
