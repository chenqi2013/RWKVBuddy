import test from 'node:test';
import assert from 'node:assert/strict';
import { createOcrProgress } from '../src/image-ocr.mjs';

test('OCR usage retains finished and failed requests without billing reused images twice', () => {
  const events = [];
  const progress = createOcrProgress(3, (_type, value) => events.push(value));
  const first = progress.start('one.png');
  progress.start('duplicate.png');
  first(10, '', { generation: { promptTokens: 100, completionTokens: 10, source: 'usage' }, metricsFinal: true });
  first(10, '', { generation: { promptTokens: 100, completionTokens: 10, source: 'usage' }, metricsFinal: true });
  assert.equal(events.at(-1).usage.completionTokens, 10);
  progress.finish('one.png', true);
  progress.finish('duplicate.png', true);
  const failed = progress.start('bad.png');
  failed(0, '', { generation: { promptTokens: 200, completionTokens: 20, source: 'usage' }, metricsFinal: true });
  progress.finish('bad.png', false);
  progress.finish('bad.png', false);
  const result = events.at(-1);
  assert.equal(result.completed, 2);
  assert.equal(result.failed, 1);
  assert.equal(result.generation, null);
  assert.equal(result.usage.promptTokens, 300);
  assert.equal(result.usage.completionTokens, 30);
  assert.equal(result.usage.requests, 2);
});

test('missing OCR input usage and estimated output stay explicit after completion', () => {
  let result;
  const progress = createOcrProgress(1, (_type, value) => { result = value; });
  progress.start('one.png')(1, '', { generation: { completionTokens: 3, source: 'estimated' } });
  progress.finish('one.png', true);
  assert.equal(result.usage.source, 'estimated');
  assert.equal(result.usage.promptTokens, null);
  assert.equal(result.usage.completionTokens, 3);
});

test('partially reported OCR input usage keeps known tokens with an incomplete flag', () => {
  let result;
  const progress = createOcrProgress(2, (_type, value) => { result = value; });
  progress.start('one.png')(1, '', { generation: { promptTokens: 150, completionTokens: 3, source: 'usage' } });
  progress.finish('one.png', true);
  progress.start('two.png')(1, '', { generation: { completionTokens: 4, source: 'usage' } });
  progress.finish('two.png', true);
  assert.equal(result.usage.promptTokens, 150);
  assert.equal(result.usage.inputComplete, false);
  assert.equal(result.usage.completionTokens, 7);
});
