const loadSensitizedAccountIds = async (pgPool, accountId) => {
  if (!accountId) return new Set();

  const { rows } = await pgPool.query('SELECT target_account_id FROM account_media_sensitizations WHERE account_id = $1', [accountId]);
  return new Set(rows.map(row => String(row.target_account_id)));
};

const isStatus = (value) => value && typeof value === 'object' && typeof value.sensitive === 'boolean' && value.account?.id;

const sensitizeStatus = (status, accountIds) => {
  if (!isStatus(status)) return status;

  let result = status;
  const replace = (changes) => {
    result = { ...result, ...changes };
  };

  if (!status.sensitive && accountIds.has(String(status.account.id))) replace({ sensitive: true });

  const reblog = sensitizeStatus(status.reblog, accountIds);
  if (reblog !== status.reblog) replace({ reblog });

  const quotedStatus = sensitizeStatus(status.quote?.quoted_status, accountIds);
  if (quotedStatus !== status.quote?.quoted_status) replace({ quote: { ...status.quote, quoted_status: quotedStatus } });

  return result;
};

const sensitizePayload = (req, payload) => {
  if (!req.sensitizedAccountIds?.size) return payload;

  return sensitizeStatus(payload, req.sensitizedAccountIds);
};

export { loadSensitizedAccountIds, sensitizePayload, sensitizeStatus };
