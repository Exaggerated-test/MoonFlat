import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { create } from '../_build/js/release/build/bridge/bridge.js';

const read = file => readFileSync(new URL('../examples/' + file, import.meta.url), 'utf8');
const examples = [
  ['orders', [
    'order_id,sku,quantity', 'ORD-7,"A,1",2', 'ORD-8,C,1',
  ], [['/orders/0/items/1/qty', 'null']]],
  ['devices', [
    '设备编号,位置,时刻,温度,在线',
    '9007199254740993,一号车间,08:00,25.60,true',
    '9007199254740993,一号车间,08:02,-0.50,false',
  ], [['/data/devices/0/groups/0/readings/1/metrics/temp', 'type']]],
  ['inventory', [
    'warehouse,sku,stock,unit_price', '"深圳, A区",A001,120,29.90', '杭州仓库,B001,0,5.00',
  ], [
    ['/0/products/1/stock', 'null'], ['/0/products/2/stock', 'missing'],
    ['/0/products/3/stock', 'type'],
  ]],
];

for (const [name, expected, problems] of examples) {
  test(name + ' example matches its reference with multiple chunk sizes', () => {
    const data = read(name + '.json');
    for (const size of [1, 7, 32, 65536]) {
      const rows = [], errors = [];
      const feed = create(read(name + '.config.json'), s => rows.push(s), (...p) => errors.push(p));
      for (let i = 0; i < data.length; i += size) {
        assert.equal(feed(data.slice(i, i + size), false), '');
      }
      assert.equal(feed('', true), '');
      assert.deepEqual(rows, expected.map(s => s + '\r\n'));
      assert.deepEqual(errors, problems);
    }
  });
}
