import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import {
  closeSync, createReadStream, mkdtempSync, openSync, readFileSync,
  rmdirSync, rmSync, statSync, writeFileSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';

const MiB = 1024 * 1024;
const cli = fileURLToPath(new URL('../cli/moonflat.mjs', import.meta.url));
const probe = new URL('./peak-rss.mjs', import.meta.url).href;
const config = {
  records: 'orders[*].items[*]',
  columns: [
    { name: 'id', source: 'parent.id', type: 'string' },
    { name: 'qty', source: 'item.qty', type: 'number' },
  ],
};

function generate(file, targetBytes, noteBytes) {
  const note = noteBytes ? 'x'.repeat(noteBytes) : undefined;
  const reference = createHash('sha256').update('id,qty\r\n');
  let batch = '{"orders":[';
  const suffix = ']}';
  let bytes = Buffer.byteLength(batch + suffix);
  let orders = 0;
  const fd = openSync(file, 'wx');
  try {
    for (;; orders++) {
      const quoted = orders % 2 === 1;
      const id = quoted ? '茶,"' + orders + '"' : 'A-' + orders;
      const qty = orders % 97 + 1;
      const order = (orders ? ',' : '') + JSON.stringify({ items: [{ qty }, { qty: 101 }], note, id });
      const length = Buffer.byteLength(order);
      if (bytes + length > targetBytes) break;
      bytes += length;
      batch += order;
      if (batch.length >= 65536) {
        writeFileSync(fd, batch);
        batch = '';
      }
      // Encode the two known ID shapes directly, independently of MoonFlat.
      const cell = quoted ? '"茶,""' + orders + '"""' : 'A-' + orders;
      reference.update(cell + ',' + qty + '\r\n' + cell + ',101\r\n');
    }
    // At most one order's worth of legal JSON whitespace.
    writeFileSync(fd, batch + ' '.repeat(targetBytes - bytes) + suffix);
  } finally {
    closeSync(fd);
  }
  return { rows: orders * 2, sha256: reference.digest('hex') };
}

async function measure(sizeMiB, chunkBytes, noteBytes) {
  const dir = mkdtempSync(join(tmpdir(), 'moonflat-bench-'));
  const files = ['orders.json', 'config.json', 'out.csv', 'errors.jsonl', 'rss.txt']
    .map(name => join(dir, name));
  const [input, settings, output, errors, rss] = files;
  try {
    writeFileSync(settings, JSON.stringify(config));
    const expected = generate(input, sizeMiB * MiB, noteBytes);
    const inputBytes = statSync(input).size;
    assert.equal(inputBytes, sizeMiB * MiB, 'Unexpected input size');

    const command = [
      '--import', probe, cli, '--input', input, '--config', settings,
      '--output', output, '--errors', errors, '--chunk-size', String(chunkBytes),
    ];
    const options = { encoding: 'utf8', env: { ...process.env, MOONFLAT_BENCH_RSS: rss } };
    const start = performance.now();
    const stdout = execFileSync(process.execPath, command, options);
    const elapsedMs = performance.now() - start;

    const counts = JSON.parse(stdout);
    assert.equal(counts.written, expected.rows, 'Unexpected row count');
    assert.equal(counts.rejected, 0, 'Unexpected rejected records');
    assert.equal(statSync(errors).size, 0, 'Unexpected diagnostics');
    const hash = createHash('sha256');
    for await (const bytes of createReadStream(output)) hash.update(bytes);
    const csvSha256 = hash.digest('hex');
    assert.equal(csvSha256, expected.sha256, 'CSV differs from reference');
    const { peakRssKiB, firstRowMs } = JSON.parse(readFileSync(rss, 'utf8'));
    assert.ok(Number.isSafeInteger(peakRssKiB) && peakRssKiB > 0, 'Missing CLI peak RSS');
    assert.ok(Number.isFinite(firstRowMs) && firstRowMs >= 0, 'Missing first-row timestamp');
    return {
      sizeMiB, inputBytes, elapsedMs: +elapsedMs.toFixed(3),
      firstRowMs: +firstRowMs.toFixed(3),
      throughputMiBps: +(sizeMiB * 1000 / elapsedMs).toFixed(3),
      rows: counts.written, rejected: counts.rejected,
      peakRssMiB: +(peakRssKiB / 1024).toFixed(3), csvSha256,
    };
  } finally {
    for (const file of files) rmSync(file, { force: true });
    rmdirSync(dir);
  }
}

async function main() {
  const { values } = parseArgs({ options: {
    sizes: { type: 'string', default: '1,10,100' },
    'chunk-size': { type: 'string', default: '65536' },
    'note-bytes': { type: 'string', default: '0' },
    help: { type: 'boolean', short: 'h' },
  } });
  if (values.help) {
    console.log('node bench/run.mjs [--sizes 1,10,100] [--chunk-size 65536] [--note-bytes 0]');
    return;
  }
  const sizes = values.sizes.split(',').map(size => {
    if (!/^[1-9]\d*$/.test(size) || !Number.isSafeInteger(Number(size) * MiB)) {
      throw new Error('--sizes expects comma-separated positive integers in MiB');
    }
    return Number(size);
  });
  const chunkBytes = Number(values['chunk-size']);
  if (!/^\d+$/.test(values['chunk-size']) || chunkBytes < 1 || chunkBytes > MiB) {
    throw new Error('--chunk-size expects 1 to 1048576 bytes');
  }
  const noteBytes = Number(values['note-bytes']);
  if (!/^\d+$/.test(values['note-bytes']) || noteBytes > 65536) {
    throw new Error('--note-bytes expects bytes from 0 to 65536');
  }
  const environment = {
    node: process.version, v8: process.versions.v8, platform: process.platform,
    arch: process.arch,
  };
  const results = [];
  for (const size of sizes) {
    const sample = await measure(size, chunkBytes, noteBytes);
    results.push(sample);
    console.error('Verified', size, 'MiB, rows:', sample.rows, 'peak RSS (MiB):', sample.peakRssMiB);
  }
  console.log(JSON.stringify({ environment, chunkBytes, noteBytes, results }, null, 2));
}

main().catch(error => {
  console.error(error.message);
  process.exitCode = 1;
});
