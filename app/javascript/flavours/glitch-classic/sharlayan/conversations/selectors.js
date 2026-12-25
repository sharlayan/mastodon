import { createSelector } from '@reduxjs/toolkit';
import { List as ImmutableList } from 'immutable';

import { me } from 'flavours/glitch-classic/initial_state';

import { isGroupedConversationMember } from './reducer';

export const makeGetConversationRecipientAccounts = () => createSelector(
  [
    (state) => state.get('accounts'),
    (_state, recipientIds) => recipientIds,
  ],
  (accounts, recipientIds) => recipientIds
    .map((id) => accounts.get(id))
    .filter(Boolean),
);

export const getConversationGroup = (state, conversationId) =>
  state.getIn(['conversations', 'items']).find(item => isGroupedConversationMember(item, conversationId));

export const recipientIdsFromStatuses = (statuses, statusIds) => {
  const ids = new Set();
  let known = false;

  statusIds.forEach(statusId => {
    const status = statuses.get(statusId);

    if (!status) {
      return;
    }

    known = true;
    ids.add(status.get('account'));
    (status.get('mentions') || ImmutableList()).forEach(mention => {
      ids.add(mention.get('id'));
    });
  });

  return known ? [...ids].filter(id => id && id !== me) : null;
};

export const getConversationThreadRecipientIds = (state, conversationId) => {
  const group = getConversationGroup(state, conversationId);

  if (group) {
    return group.get('accounts').toArray();
  }

  return recipientIdsFromStatuses(
    state.get('statuses'),
    state.getIn(['timelines', `conversation:${conversationId}`, 'items'], ImmutableList()),
  );
};
