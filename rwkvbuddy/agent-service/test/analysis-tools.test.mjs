import test from 'node:test';
import assert from 'node:assert/strict';
import { calculate, analysisTool } from '../src/analysis-tools.mjs';
import { projectTool } from '../src/project-workspace.mjs';

test('calculator evaluates the reported comma-separated batch independently', () => {
  const input = '5785.38*0.06, 1430.19*0.06, 49.94*0.13, 338.94*0.13, 228.25*0.06, 50000*0.17';
  const expected = [347.1228, 85.8114, 6.4922, 44.0622, 13.695, 8500];
  const result = calculate(input);
  assert.equal(result.results.length, expected.length);
  result.results.forEach((item, i) => assert.ok(Math.abs(item.result - expected[i]) < 1e-9));
  assert.equal(calculate('(1+2)*3').result, 9);
});

test('both tool entry points accept expression arrays and reject invalid batch items', async () => {
  const args = { expressions: ['6*7', '100-15'] };
  assert.deepEqual(analysisTool('calculator', args).results.map(item => item.result), [42, 85]);
  assert.deepEqual((await projectTool('calculator', args)).results.map(item => item.result), [42, 85]);
  assert.throws(() => calculate(['6*7', 'process.exit()']));
  assert.throws(() => calculate('6*7,1/0'));
  assert.throws(() => calculate([]));
});

test('financial percentages in the customer batch work through both calculator entry points', async () => {
  const expressions = ['250000*13%', '88000*13%', '405000-(3200+2040+2275+3250+5400+4800)'];
  const expected = [32500, 11440, 384035];
  const args = { expressions };
  assert.deepEqual(calculate(expressions.join(', ')).results.map(item => item.result), expected);
  assert.deepEqual(analysisTool('calculator', args).results.map(item => item.result), expected);
  assert.deepEqual((await projectTool('calculator', args)).results.map(item => item.result), expected);
});

test('postfix percentages preserve parentheses, signed values and binary remainder', () => {
  for (const [expression, expected] of [
    ['13%', 0.13], ['250000*(13%)', 32500], ['(100+50)%', 1.5],
    ['250000*(-13%)', -32500], ['(13%)+5', 5.13],
    ['17%5', 2], ['17%-5', 2], ['-17%5', -2], ['100%(1+2)', 1],
  ]) assert.ok(Math.abs(calculate(expression).result - expected) < 1e-9, expression);
  for (const expression of ['%13', '13%%', '1/0%', '17%0', 'process.exit()']) {
    assert.throws(() => calculate(expression), expression);
  }
});
