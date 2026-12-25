import { fromJS } from 'immutable';

import {
  getConversationGroup,
  getConversationThreadRecipientIds,
  makeGetConversationRecipientAccounts,
  recipientIdsFromStatuses,
} from '../selectors';

vi.mock('flavours/glitch-classic/initial_state', () => ({ me: 'self' }));

describe('conversation selectors', () => {
  it('keeps recipient accounts stable while compose state changes', () => {
    const getRecipientAccounts = makeGetConversationRecipientAccounts();
    const recipientIds = ['first', 'missing', 'second'];
    const state = fromJS({
      accounts: {
        first: { id: 'first', username: 'alice' },
        second: { id: 'second', username: 'bob' },
      },
      direct_compose: { conversation: { text: '' } },
    });
    const changedCompose = state.setIn(
      ['direct_compose', 'conversation', 'text'],
      'a',
    );

    expect(getRecipientAccounts(changedCompose, recipientIds)).toBe(
      getRecipientAccounts(state, recipientIds),
    );
    expect(
      getRecipientAccounts(state, recipientIds)
        .map((account) => account.get('username')),
    ).toEqual(['alice', 'bob']);
  });

  it('resolves thread recipients from the containing group before loaded statuses', () => {
    const state = fromJS({
      conversations: {
        items: [
          { id: 'latest', accounts: ['alice'], member_ids: ['pinned', 'latest'] },
        ],
      },
      statuses: {
        newer: { account: 'self', mentions: [{ id: 'bob' }, { id: 'carol' }] },
        older: { account: 'bob', mentions: [{ id: 'self' }] },
      },
      timelines: {
        'conversation:unlisted': { items: [null, 'newer', 'missing', 'older'] },
        'conversation:loading': { items: [] },
      },
    });

    expect(getConversationGroup(state, 'latest').get('id')).toBe('latest');
    expect(getConversationGroup(state, 'pinned').get('id')).toBe('latest');
    expect(getConversationGroup(state, 'unlisted')).toBeUndefined();
    expect(getConversationThreadRecipientIds(state, 'pinned')).toEqual(['alice']);
    expect(getConversationThreadRecipientIds(state, 'unlisted')).toEqual(['bob', 'carol']);
    expect(getConversationThreadRecipientIds(state, 'loading')).toBeNull();
    expect(getConversationThreadRecipientIds(state, 'unknown')).toBeNull();
    expect(recipientIdsFromStatuses(state.get('statuses'), ['older', 'newer'])).toEqual(['bob', 'carol']);
  });
});
