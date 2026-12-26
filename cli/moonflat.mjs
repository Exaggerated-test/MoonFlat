#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { randomUUID } from 'node:crypto';

const MiB = 1024 * 1024;
const usage = `Usage: node cli/moonflat.mjs --config FILE --input FILE --output FILE --errors FILE [--chunk-size BYTES]

Read UTF-8 JSON and write CSV and JSON Lines diagnostics to two new files.
The config must be at most 1 MiB. Chunk size is 1..1048576 bytes (default 65536).
Run moon build --target js --release before using this command.`;

function parseArgs(args) {
  const required = ['config', 'input', 'output', 'errors'];
  const options = Object.create(null);
  for (let i = 0; i < args.length; i += 2) {
    const flag = args[i];
    const key = flag.slice(2);
    if (!flag.startsWith('--') || ![...required, 'chunk-size'].includes(key)) {
      throw new Error(`Unknown argument: ${flag}`);
    }
    if (key in options) throw new Error(`Duplicate option: ${flag}`);
    const value = args[i + 1];
    if (!value || value.startsWith('--')) throw new Error(`Missing value for ${flag}`);
    options[key] = value;
  }
  for (const key of required) {
    if (!(key in options)) throw new Error(`Missing --${key}`);
  }
  const size = options['chunk-size'] ?? '65536';
  if (!/^\d+$/.test(size) || Number(size) < 1 || Number(size) > MiB) {
    throw new Error('--chunk-size must be a whole number from 1 to 1048576');
  }
  return { ...options, chunkSize: Number(size) };
}

function sameFile(a, b) {
  return a.dev === b.dev && a.ino === b.ino;
}

function destination(file) {
  if (fs.lstatSync(file, { throwIfNoEntry: false })) {
    throw new Error(`Destination already exists: ${file}`);
  }
  if (file.endsWith('/') || (process.platform === 'win32' && file.endsWith('\\'))) {
    throw new Error(`Expected a file path: ${file}`);
  }
  return path.join(fs.realpathSync(path.dirname(file)), path.basename(file));
}

// A private sibling permits no-clobber publication via a hard link. Renaming
// would replace a file created by another process during a long conversion.
class StagedFile {
  pending = '';
  published = false;

  constructor(file) {
    this.file = file;
    this.temp = path.join(path.dirname(file), `.moonflat-${randomUUID()}.tmp`);
    this.fd = fs.openSync(this.temp, 'wx', 0o600);
  }

  append(text) {
    this.pending += text;
    if (this.pending.length >= 65536) this.flush();
  }

  flush() {
    if (this.pending.length) fs.writeFileSync(this.fd, this.pending, 'utf8');
    this.pending = '';
  }

  close() {
    const fd = this.fd;
    this.fd = undefined;
    if (fd !== undefined) fs.closeSync(fd);
  }

  finish() {
    this.flush();
    fs.fsyncSync(this.fd);
    this.close();
  }

  publish() {
    fs.linkSync(this.temp, this.file);
    this.published = true;
  }

  cleanup(committed) {
    try {
      this.close();
      if (this.published && !committed) {
        const current = fs.lstatSync(this.file, { bigint: true, throwIfNoEntry: false });
        if (current && sameFile(current, fs.statSync(this.temp, { bigint: true }))) {
          fs.unlinkSync(this.file);
        }
      }
    } finally {
      fs.unlinkSync(this.temp);
    }
  }
}

function readConfig(file) {
  // Read at most one byte past the limit even if the file grows after stat.
  const bytes = Buffer.allocUnsafe(MiB + 1);
  const fd = fs.openSync(file, 'r');
  try {
    let offset = 0;
    for (;;) {
      const n = fs.readSync(fd, bytes, offset, bytes.length - offset);
      if (!n) break;
      offset += n;
      if (offset > MiB) throw new Error('Config exceeds 1 MiB');
    }
    return new TextDecoder('utf-8', { fatal: true }).decode(bytes.subarray(0, offset));
  } finally {
    fs.closeSync(fd);
  }
}

function streamInput(file, chunkSize, feed) {
  const decoder = new TextDecoder('utf-8', { fatal: true });
  const buffer = Buffer.allocUnsafe(chunkSize);
  const fd = fs.openSync(file, 'r');
  try {
    for (;;) {
      const n = fs.readSync(fd, buffer);
      // One decoder handles the BOM, split code points and a truncated final byte.
      const text = n ? decoder.decode(buffer.subarray(0, n), { stream: true }) : decoder.decode();
      const failure = feed(text, n === 0);
      if (failure) throw new Error(failure);
      if (!n) break;
    }
  } finally {
    fs.closeSync(fd);
  }
}

async function convert({ config, input, output, errors, chunkSize }) {
  const cfg = fs.statSync(config, { bigint: true });
  const src = fs.statSync(input, { bigint: true });
  if (!cfg.isFile() || !src.isFile()) throw new Error('Config and input must be regular files');
  if (sameFile(cfg, src)) throw new Error('Config and input must be distinct files');
  const targets = [destination(output), destination(errors)];
  if (path.relative(...targets) === '') throw new Error('Output and errors must be distinct files');
  const spec = readConfig(config);
  const { create } = await import('../_build/js/release/build/bridge/bridge.js');
  const files = [];
  let committed = false;
  try {
    for (const file of targets) files.push(new StagedFile(file));
    const [csv, problems] = files;
    let written = 0;
    let rejected = 0;
    let header = true;
    const feed = create(spec, row => {
      if (!header && written === 0) performance.mark('moonflat:first-row');
      csv.append(row);
      if (!header) written++;
      header = false;
    }, (pointer, reason) => {
      problems.append(JSON.stringify({ pointer, reason }) + '\n');
      rejected++;
    });
    streamInput(input, chunkSize, feed);
    for (const file of files) file.finish();
    for (const file of files) file.publish();
    committed = true;
    return { written, rejected };
  } finally {
    for (const file of files) {
      try {
        file.cleanup(committed);
      } catch (error) {
        console.error('moonflat: cleanup failed:', error.message);
        process.exitCode = 1;
      }
    }
  }
}

const args = process.argv.slice(2);
try {
  if (args.length === 1 && args[0] === '--help') console.log(usage);
  else console.log(JSON.stringify(await convert(parseArgs(args))));
} catch (error) {
  console.error('moonflat:', error.message ?? String(error));
  if (error.code === 'ERR_MODULE_NOT_FOUND') console.error('Run moon build --target js --release first.');
  process.exitCode = 1;
}
