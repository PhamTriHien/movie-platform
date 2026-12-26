import { execFileSync, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const srcRoot = path.resolve(__dirname, '../src');
const scriptsRoot = __dirname;

function collectFilesByExtension(dir, ext) {
  const results = [];
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    if (entry.isDirectory() && entry.name === '__pycache__') {
      continue;
    }
    const fullPath = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      results.push(...collectFilesByExtension(fullPath, ext));
    } else if (entry.isFile() && entry.name.endsWith(ext)) {
      results.push(fullPath);
    }
  }
  return results;
}

function findPythonBinary() {
  const configured = String(process.env.ASR_PYTHON_BIN || '').trim();
  const candidates = configured ? [configured, 'python3', 'python'] : ['python3', 'python'];
  for (const candidate of candidates) {
    const probe = spawnSync(candidate, ['--version'], { stdio: 'ignore' });
    if (!probe.error && probe.status === 0) {
      return candidate;
    }
  }
  return null;
}

const jsFiles = [
  ...collectFilesByExtension(srcRoot, '.js'),
  ...collectFilesByExtension(scriptsRoot, '.js'),
].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

for (const filePath of jsFiles) {
  execFileSync(process.execPath, ['--check', filePath], { stdio: 'inherit' });
}

const pyFiles = collectFilesByExtension(scriptsRoot, '.py').sort((a, b) =>
  a < b ? -1 : a > b ? 1 : 0
);
let pyCheckedCount = 0;
if (pyFiles.length > 0) {
  const pythonBin = findPythonBinary();
  if (pythonBin) {
    const pyCacheDir = fs.mkdtempSync(path.join(os.tmpdir(), 'movie-api-pycache-'));
    try {
      execFileSync(pythonBin, ['-m', 'py_compile', ...pyFiles], {
        stdio: 'inherit',
        env: { ...process.env, PYTHONPYCACHEPREFIX: pyCacheDir },
      });
      pyCheckedCount = pyFiles.length;
    } finally {
      fs.rmSync(pyCacheDir, { recursive: true, force: true });
    }
  } else if (process.env.CI) {
    console.error(
      `Python interpreter not found on PATH in CI; cannot py_compile ${pyFiles.length} script(s).`
    );
    process.exit(1);
  } else {
    console.log(
      `Python interpreter not found on PATH; skipped py_compile for ${pyFiles.length} script(s).`
    );
  }
}

console.log(
  `Syntax check passed for ${jsFiles.length} JS files` +
    (pyCheckedCount > 0
      ? ` and ${pyCheckedCount} Python scripts (${pyFiles.map((f) => path.basename(f)).join(', ')}).`
      : '.')
);
