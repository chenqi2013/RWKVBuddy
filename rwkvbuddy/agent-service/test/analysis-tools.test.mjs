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
