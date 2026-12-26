import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const cli = fileURLToPath(new URL('../cli/moonflat.mjs', import.meta.url));
const config = JSON.stringify({
  records: 'orders[*].items[*]',
  columns: [
    { name: 'id', source: 'parent.id', type: 'string' },
    { name: 'qty', source: 'item.qty', type: 'number' },
  ],
});
const empty = '{"orders":[]}';
const args = ['--config', 'spec.json', '--input', 'in.json',
  '--output', 'out.csv', '--errors', 'errors.jsonl'];

function fixture(t, input = empty, spec = config) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'moonflat cli-'));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const file = name => path.join(dir, name);
  fs.writeFileSync(file('spec.json'), spec);
  fs.writeFileSync(file('in.json'), input);
  const run = (options = args, nodeArgs = []) => {
    const result = spawnSync(process.execPath, [...nodeArgs, cli, ...options], {
      cwd: dir, encoding: 'utf8', timeout: 15000,
    });
    assert.ifError(result.error);
    assert.equal(result.signal, null);
    return result;
  };
  const read = name => fs.readFileSync(file(name), 'utf8');
  const files = (...others) => assert.deepEqual(
    fs.readdirSync(dir).sort(), ['in.json', 'spec.json', ...others].sort(),
  );
  return { run, read, files, file };
}

function summary(result, written, rejected) {
  assert.equal(result.status, 0, result.stderr);
  assert.equal(result.stderr, '');
  assert.equal(result.stdout.trim().split('\n').length, 1);
  const stats = JSON.parse(result.stdout);
  assert.equal(stats.written, written);
  assert.equal(stats.rejected, rejected);
}

function failure(result, pattern = /\S/) {
  assert.notEqual(result.status, 0);
  assert.equal(result.stdout, '');
  assert.match(result.stderr, pattern);
}

test('help, required options and chunk bounds', t => {
  const { run, files } = fixture(t);
  const help = run(['--help']);
  assert.equal(help.status, 0);
  assert.match(help.stdout, /--chunk-size/);
  failure(run(args.slice(0, -2)), /--errors/);
  failure(run([...args, '--input', 'other.json']), /Duplicate/);
  for (const value of ['0', '1048577', '1.5', '1e4']) {
    failure(run([...args, '--chunk-size', value]), /--chunk-size/);
  }
  files();
});

test('one-byte chunks decode BOM, Unicode and CSV escaping; later parent fields work', t => {
  const data = '\uFEFF{"orders":[{"items":[{"qty":9007199254740993}],"id":"蓝🌙,\\"Q\\"\\n"}]}';
  const { run, files, read } = fixture(t, data, '\uFEFF' + config);
  summary(run([...args, '--chunk-size', '1']), 1, 0);
  assert.equal(read('out.csv'), 'id,qty\r\n"蓝🌙,""Q""\n",9007199254740993\r\n');
  assert.equal(read('errors.jsonl'), '');
  files('out.csv', 'errors.jsonl');
});

test('bad fields generate JSON Lines without dropping later rows', t => {
  const { run, read } = fixture(t,
    '{"orders":[{"id":"A","items":[{},{"qty":null},{"qty":"3"},{"qty":5}]}]}');
  summary(run(), 1, 3);
  assert.equal(read('out.csv'), 'id,qty\r\nA,5\r\n');
  const lines = read('errors.jsonl').split('\n');
  assert.equal(lines.pop(), '');
  assert.deepEqual(lines.map(line => JSON.parse(line)), ['missing', 'null', 'type'].map(
    (reason, index) => ({ pointer: `/orders/0/items/${index}/qty`, reason }),
  ));
});

test('both outputs survive buffer flushes across multiple input chunks', t => {
  const id = 'line-' + 'x'.repeat(48);
  const count = 1500;
  const parent = JSON.stringify({ id, items: [{ qty: 7 }, {}] });
  const { run, read } = fixture(t, `{"orders":[${Array(count).fill(parent).join(',')}]}`);
  summary(run(), count, count);
  assert.equal(read('out.csv'), 'id,qty\r\n' + `${id},7\r\n`.repeat(count));
  const lines = read('errors.jsonl').trimEnd().split('\n');
  assert.equal(lines.length, count);
  for (const [index, line] of lines.entries()) {
    assert.deepEqual(JSON.parse(line), {
      pointer: `/orders/${index}/items/1/qty`, reason: 'missing',
    });
  }
});

test('an empty array writes only a header at maximum chunk and config sizes', t => {
  const { run, read } = fixture(t, empty, config.padEnd(1048576));
  summary(run([...args, '--chunk-size', '1048576']), 0, 0);
  assert.equal(read('out.csv'), 'id,qty\r\n');
  assert.equal(read('errors.jsonl'), '');
});

test('reject invalid, oversized or non-UTF-8 config without leaving files', t => {
  const { run, file, files } = fixture(t);
  for (const spec of ['{}', '{', config.padEnd(1048577), Buffer.from([0xff])]) {
    fs.writeFileSync(file('spec.json'), spec);
    failure(run());
    files();
  }
});

test('rollback after valid rows followed by malformed JSON or invalid UTF-8', t => {
  const { run, file, files } = fixture(t);
  const row = '{"id":"R","items":[{"qty":3},{"qty":null}]}';
  const good = Buffer.from(`{"orders":[${Array(1200).fill(row).join(',')}]}`);
  for (const data of [
    good.subarray(0, -1), Buffer.concat([good, Buffer.from(' trailing')]),
    Buffer.concat([good, Buffer.from([0xf0, 0x9f])]),
    Buffer.from([0x22, 0xff, 0x22]),
  ]) {
    fs.writeFileSync(file('in.json'), data);
    failure(run([...args, '--chunk-size', '128']));
    files();
  }
});

test('refuse existing files, aliases and in-place writes', t => {
  const { run, file, read, files } = fixture(t);
  failure(run([...args.slice(0, -1), './out.csv']), /distinct/);
  failure(run([...args.slice(0, -1), 'in.json']), /exists/);
  assert.equal(read('in.json'), empty);
  fs.linkSync(file('spec.json'), file('alias.json'));
  failure(run([...args.slice(0, 3), 'alias.json', ...args.slice(4)]), /distinct/);
  fs.writeFileSync(file('errors.jsonl'), 'preserve me');
  failure(run(), /exists/);
  assert.equal(read('errors.jsonl'), 'preserve me');
  files('alias.json', 'errors.jsonl');
});

test('a failed flush or a competing publisher cannot leave a partial result', t => {
  const row = { id: 'x'.repeat(1024), items: [{ qty: 1 }] };
  const { run, files, read } = fixture(t, JSON.stringify({ orders: Array(80).fill(row) }));
  // Inject deterministic failures only in the child, without filling a real disk.
  const inject = code => run(args, ['--import', 'data:text/javascript,' +
    encodeURIComponent("import fs from 'node:fs';" + code)]);
  failure(inject("fs.writeFileSync = () => { throw new Error('write failed'); };"), /write failed/);
  files();
  failure(inject("fs.fsyncSync = () => { throw new Error('disk full'); };"), /disk full/);
  files();
  failure(inject(`
    const link = fs.linkSync;
    fs.linkSync = (src, dst) => {
      if (dst.endsWith('errors.jsonl')) fs.writeFileSync(dst, 'other job');
      link(src, dst);
    };
  `), /EEXIST/);
  assert.equal(read('errors.jsonl'), 'other job');
  files('errors.jsonl');
});
