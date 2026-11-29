import assert from 'node:assert';
import { test } from 'node:test';

import { loadSensitizedAccountIds, sensitizePayload } from './media_sensitization.js';

const status = (accountId, extra = {}) => ({ id: `s${accountId}`, sensitive: false, account: { id: accountId }, ...extra });

test('forces sensitive on statuses, reblogs and quotes from targeted accounts without mutating the shared payload', () => {
  const req = { sensitizedAccountIds: new Set(['2']) };
  const direct = status('2');
  const reblog = status('1', { reblog: status('2') });
  const quote = status('1', { quote: { state: 'accepted', quoted_status: status('2') } });

  assert.strictEqual(sensitizePayload(req, direct).sensitive, true);
  assert.strictEqual(direct.sensitive, false);

  const sensitizedReblog = sensitizePayload(req, reblog);
  assert.strictEqual(sensitizedReblog.sensitive, false);
  assert.strictEqual(sensitizedReblog.reblog.sensitive, true);
  assert.strictEqual(reblog.reblog.sensitive, false);

  const sensitizedQuote = sensitizePayload(req, quote);
  assert.strictEqual(sensitizedQuote.quote.quoted_status.sensitive, true);
  assert.strictEqual(sensitizedQuote.quote.state, 'accepted');
  assert.strictEqual(quote.quote.quoted_status.sensitive, false);
});

test('returns the same payload when nothing applies', () => {
  const untouched = status('3', { reblog: status('4') });

  assert.strictEqual(sensitizePayload({ sensitizedAccountIds: new Set(['2']) }, untouched), untouched);
  assert.strictEqual(sensitizePayload({ sensitizedAccountIds: new Set() }, untouched), untouched);
  assert.strictEqual(sensitizePayload({}, untouched), untouched);
  assert.strictEqual(sensitizePayload({ sensitizedAccountIds: new Set(['2']) }, '123'), '123');
  assert.deepStrictEqual(sensitizePayload({ sensitizedAccountIds: new Set(['2']) }, { account: { id: '2' }, type: 'follow' }), { account: { id: '2' }, type: 'follow' });
});

test('loads targeted account ids as strings', async () => {
  const calls = [];
  const pgPool = {
    query: async (sql, params) => {
      calls.push(params);
      return { rows: [{ target_account_id: '10' }, { target_account_id: 11 }] };
    },
  };

  assert.deepStrictEqual(await loadSensitizedAccountIds(pgPool, '1'), new Set(['10', '11']));
  assert.deepStrictEqual(calls, [['1']]);
  assert.deepStrictEqual(await loadSensitizedAccountIds(pgPool, null), new Set());
});
