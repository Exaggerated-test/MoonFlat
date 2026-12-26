import assert from 'node:assert/strict';
import { test } from 'node:test';
import { create } from '../_build/js/release/build/bridge/bridge.js';

const config = JSON.stringify({
  records: 'data.orders[*].lines[*].items[*]',
  columns: [
    { name: 'order', source: 'parent.id', type: 'string' },
    { name: '商品', source: 'item.name', type: 'string' },
    { name: 'qty', source: 'item.info.q/~', type: 'number' },
  ],
});

function seeded(seed) {
  return limit => {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return Math.floor(seed / 0x100000000 * limit);
  };
}

function document(random) {
  const special = '中文🍊,"\\[{}]\r\n';
  const text = () => special + random(100) + ['\\', '"', '],{', '\n', '🎈'][random(5)];
  const noise = { data: { orders: [null, {}, [false, 1.5, { items: [text()] }]] } };
  const orders = Array.from({ length: 5 }, (_, i) => {
    const id = text();
    const lines = Array.from({ length: 1 + random(3) }, () => ({
      items: Array.from({ length: random(6) }, () => ({
        name: text(),
        ignored: [text(), null, { nested: [true, false] }],
        info: { 'q/~': [undefined, null, '3', random(100), -random(100)][random(5)] },
      })),
    }));
    return i % 2 ? { lines, id } : { id, lines };
  });
  return { before: noise, data: { unrelated: [noise], orders, extra: text() }, after: noise };
}

// Ordinary whole-document JS traversal is the oracle, independent of the
// bridge's token boundaries, path language and CSV implementation.
function reference(input) {
  const rows = ['order,商品,qty\r\n'], errors = [];
  const quote = s => /[",\r\n]/.test(s) ? '"' + s.replaceAll('"', '""') + '"' : s;
  for (const [i, order] of JSON.parse(input).data.orders.entries()) {
    for (const [j, line] of order.lines.entries()) {
      for (const [k, item] of line.items.entries()) {
        const qty = item.info['q/~'];
        if (typeof qty === 'number') {
          rows.push([quote(order.id), quote(item.name), String(qty)].join(',') + '\r\n');
        } else {
          const reason = qty === undefined ? 'missing' : qty === null ? 'null' : 'type';
          errors.push(['/data/orders/' + i + '/lines/' + j + '/items/' + k + '/info/q~1~0', reason]);
        }
      }
    }
  }
  return { rows, errors };
}

test('seeded nested exports match the whole-document reference across UTF-16 splits', () => {
  const random = seeded(0x5eed2026), widths = seeded(0xdecafbad);
  for (let trial = 0; trial < 10; trial++) {
    const input = JSON.stringify(document(random), null, trial % 2 ? 2 : 0);
    const expected = reference(input);
    for (const max of [1, 37, 1024]) {
      const rows = [], errors = [];
      const feed = create(config, row => rows.push(row), (path, reason) => errors.push([path, reason]));
      const label = 'trial ' + trial + ', max chunk ' + max;
      for (let i = 0; i < input.length;) {
        const end = Math.min(input.length, i + 1 + widths(max));
        assert.equal(feed(input.slice(i, end), end === input.length), '', label + ', offset ' + i);
        i = end;
      }
      assert.deepEqual({ rows, errors }, expected, label);
    }
  }
});
