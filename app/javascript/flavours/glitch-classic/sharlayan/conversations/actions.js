import { Set as ImmutableSet } from 'immutable';

import { me } from 'flavours/glitch-classic/initial_state';

import { getConversationThreadRecipientIds } from './selectors';

const TIMELINE_PREFIX = 'conversation:';

const recipientSet = ids => ImmutableSet(ids).delete(me);

const threadReceivesConversation = (state, conversationId, conversation, recipients) => {
  if (conversationId === conversation.id) {
    return true;
  }

  const threadRecipientIds = getConversationThreadRecipientIds(state, conversationId);

  return threadRecipientIds !== null && recipientSet(threadRecipientIds).equals(recipients);
};

export const groupedConversationParams = (maxId, preserveGroup = false) => ({
  max_id: maxId,
  grouped: '1',
  ...(preserveGroup ? { preserve_group: '1' } : {}),
});

export const expandGroupedConversationStatuses = (expandTimeline, conversationId, { maxId, preserveGroup = false } = {}) =>
  expandTimeline(`${TIMELINE_PREFIX}${conversationId}`, `/api/v1/conversations/${conversationId}/statuses`, { max_id: maxId, ...(preserveGroup ? { preserve_group: '1' } : {}) });

export const updateGroupedConversationTimeline = ({ dispatch, getState, updateTimeline, conversation }) => {
  if (!conversation.last_status) return;

  const state = getState();
  const recipients = recipientSet(conversation.accounts.map(account => account.id));

  state.get('timelines').keySeq().toArray()
    .filter(timelineId => timelineId.startsWith(TIMELINE_PREFIX))
    .filter(timelineId => threadReceivesConversation(state, timelineId.slice(TIMELINE_PREFIX.length), conversation, recipients))
    .forEach(timelineId => {
      dispatch(updateTimeline(timelineId, conversation.last_status));
    });
};

export const deleteGroupedConversationMembers = (api, memberIds) =>
  Promise.all(memberIds.map(id => api().delete(`/api/v1/conversations/${id}`)));
