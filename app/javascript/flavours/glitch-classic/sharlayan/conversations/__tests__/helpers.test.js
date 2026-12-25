import { List as ImmutableList, Map as ImmutableMap } from 'immutable';

import { CONVERSATIONS_READ, updateConversations } from 'flavours/glitch-classic/actions/conversations';
import conversationsReducer from 'flavours/glitch-classic/reducers/conversations';

import {
  deleteGroupedConversationMembers,
  expandGroupedConversationStatuses,
  groupedConversationParams,
  updateGroupedConversationTimeline,
} from '../actions';
import {
  mergeGroupedConversation,
  mergeGroupedConversationMemberIds,
  sharlayanConversationToMap,
} from '../reducer';

vi.mock('flavours/glitch-classic/initial_state', async importOriginal => ({ ...(await importOriginal()), me: 'self' }));
vi.mock('flavours/glitch-classic/actions/timelines', async importOriginal => ({
  ...(await importOriginal()),
  updateTimeline: vi.fn((timelineId, status) => ({ type: 'TEST_TIMELINE_UPDATE', timelineId, status })),
}));

const conversation = ({
  id,
  accountIds = ['account-id'],
  unread = false,
  lastStatus = null,
  memberIds,
}) => ImmutableMap({
  id,
  accounts: ImmutableList(accountIds),
  unread,
  last_status: lastStatus,
  member_ids: ImmutableList(memberIds || [id]),
});

describe('Sharlayan grouped conversations', () => {
  it('normalizes member IDs and merges streaming updates by recipient set', () => {
    const base = ImmutableMap({ id: 'second', accounts: ImmutableList(['account-id']), unread: true, last_status: 'status-id' });
    const incoming = sharlayanConversationToMap(base, { id: 'second', member_ids: ['first', 'second'] });
    const existing = conversation({ id: 'first', unread: false, lastStatus: 'older-status' });

    expect(incoming.get('member_ids').toArray()).toEqual(['first', 'second']);
    expect(mergeGroupedConversation(ImmutableList([existing]), incoming).toJS()).toEqual([
      {
        id: 'first',
        accounts: ['account-id'],
        unread: true,
        last_status: 'status-id',
        member_ids: ['first', 'second'],
      },
    ]);
  });

  it('preserves a grouped timeline status when a streaming update has none', () => {
    const existing = conversation({ id: 'first', lastStatus: 'status-id' });
    const incoming = conversation({ id: 'second', lastStatus: null });

    expect(mergeGroupedConversation(ImmutableList([existing]), incoming).getIn([0, 'last_status'])).toBe('status-id');
    expect(mergeGroupedConversationMemberIds(existing, incoming).get('member_ids').toArray()).toEqual(['first', 'second']);
  });

  it('keeps grouped action contracts for status expansion, timeline updates, and member deletion', async () => {
    const expandTimeline = vi.fn(() => 'expanded');
    const dispatch = vi.fn();
    const updateTimeline = vi.fn(() => ({ type: 'TIMELINE_UPDATE' }));
    const getState = () => ImmutableMap({
      conversations: ImmutableMap({ items: ImmutableList([conversation({ id: 'conversation-id' })]) }),
      timelines: ImmutableMap({ 'conversation:conversation-id': ImmutableMap() }),
    });
    const api = vi.fn(() => ({ delete: vi.fn(() => Promise.resolve()) }));

    expect(groupedConversationParams('status-id')).toEqual({ max_id: 'status-id', grouped: '1' });
    expect(expandGroupedConversationStatuses(expandTimeline, 'conversation-id', { maxId: 'status-id' })).toBe('expanded');
    expect(expandTimeline).toHaveBeenCalledWith('conversation:conversation-id', '/api/v1/conversations/conversation-id/statuses', { max_id: 'status-id' });

    updateGroupedConversationTimeline({
      dispatch,
      getState,
      updateTimeline,
      conversation: { accounts: [{ id: 'account-id' }], last_status: { id: 'status-id' } },
    });
    expect(updateTimeline).toHaveBeenCalledWith('conversation:conversation-id', { id: 'status-id' });

    await deleteGroupedConversationMembers(api, ['first', 'second']);
    expect(api).toHaveBeenCalledTimes(2);
  });

  it('delivers a streamed conversation to every open thread of the same recipient group', () => {
    const dispatch = vi.fn();
    const updateTimeline = vi.fn((timelineId, status) => ({ timelineId, status }));
    const status = (account, mentions) => ImmutableMap({ account, mentions: ImmutableList(mentions.map(id => ImmutableMap({ id }))) });
    const timeline = items => ImmutableMap({ items: ImmutableList(items) });
    const getState = () => ImmutableMap({
      conversations: ImmutableMap({
        items: ImmutableList([conversation({ id: 'latest', accountIds: ['alice'], memberIds: ['pinned', 'latest'] })]),
      }),
      statuses: ImmutableMap({
        'from-bob': status('bob', ['self']),
        'to-bob-and-carol': status('self', ['bob', 'carol']),
        'to-self': status('self', []),
      }),
      timelines: ImmutableMap({
        home: timeline(['from-bob']),
        'conversation:pinned': timeline([]),
        'conversation:unlisted': timeline([null, 'from-bob']),
        'conversation:wider': timeline(['to-bob-and-carol', 'from-bob']),
        'conversation:loading': timeline([]),
        'conversation:notes': timeline(['to-self']),
      }),
    });
    const deliveredTo = (id, accountIds) => {
      dispatch.mockClear();
      updateGroupedConversationTimeline({
        dispatch,
        getState,
        updateTimeline,
        conversation: { id, accounts: accountIds.map(accountId => ({ id: accountId })), last_status: { id: 'incoming' } },
      });

      return dispatch.mock.calls.map(([action]) => action.timelineId);
    };

    expect(deliveredTo('new-thread', ['alice'])).toEqual(['conversation:pinned']);
    expect(deliveredTo('new-thread', ['bob'])).toEqual(['conversation:unlisted']);
    expect(deliveredTo('new-thread', ['carol', 'bob'])).toEqual(['conversation:wider']);
    expect(deliveredTo('loading', ['dave'])).toEqual(['conversation:loading']);
    expect(deliveredTo('new-thread', ['self'])).toEqual(['conversation:notes']);
    expect(deliveredTo('new-thread', ['dave'])).toEqual([]);
  });

  it('keeps delivering to open threads while the preserved group list is refetched', () => {
    const dispatch = vi.fn();
    const getState = () => ImmutableMap({
      settings: ImmutableMap({ direct: ImmutableMap({ preserve_group_on_new_mentions: true }) }),
      conversations: ImmutableMap({
        items: ImmutableList([
          conversation({ id: 'direct', accountIds: ['bob'] }),
          conversation({ id: 'group', accountIds: ['bob', 'carol'] }),
        ]),
      }),
      statuses: ImmutableMap(),
      timelines: ImmutableMap({ 'conversation:group': ImmutableMap({ items: ImmutableList() }) }),
    });

    updateConversations({ id: 'group', accounts: [{ id: 'bob' }, { id: 'carol' }], last_status: { id: 'incoming' } })(dispatch, getState);

    expect(dispatch.mock.calls.map(([action]) => action.type)).toEqual([undefined, 'TEST_TIMELINE_UPDATE']);
    expect(dispatch).toHaveBeenLastCalledWith({ type: 'TEST_TIMELINE_UPDATE', timelineId: 'conversation:group', status: { id: 'incoming' } });
  });

  it('marks the group read when a thread is opened by any member ID', () => {
    const state = conversationsReducer(undefined, { type: '@@INIT' }).set('items', ImmutableList([
      conversation({ id: 'latest', unread: true, memberIds: ['pinned', 'latest'] }),
      conversation({ id: 'other', accountIds: ['other-account'], unread: true }),
    ]));

    expect(conversationsReducer(state, { type: CONVERSATIONS_READ, id: 'pinned' }).get('items').map(item => item.get('unread')).toArray()).toEqual([false, true]);
  });
});
