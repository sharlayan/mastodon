import type { useIntl } from 'react-intl';
import { defineMessages } from 'react-intl';

import { isFulfilled } from '@reduxjs/toolkit';

import { refetchAccount } from '@/flavours/glitch-classic/actions/accounts';
import { fetchRelationshipsSuccess } from '@/flavours/glitch-classic/actions/accounts_typed';
import {
  showAlert,
  showAlertForError,
} from '@/flavours/glitch-classic/actions/alerts';
import {
  initDomainMuteModal,
  unmuteDomain,
} from '@/flavours/glitch-classic/actions/domain_mutes';
import { createReactionMute } from '@/flavours/glitch-classic/actions/reaction_mutes';
import {
  apiRequestDelete,
  apiRequestPost,
} from '@/flavours/glitch-classic/api';
import type { ApiRelationshipJSON } from '@/flavours/glitch-classic/api_types/relationships';
import {
  avatarDecorationsEnabled,
  showAvatarDecorations,
} from '@/flavours/glitch-classic/initial_state';
import type { Account } from '@/flavours/glitch-classic/models/account';
import type { MenuItem } from '@/flavours/glitch-classic/models/dropdown_menu';
import type { Relationship } from '@/flavours/glitch-classic/models/relationship';
import type { AppDispatch } from '@/flavours/glitch-classic/store';
import RefreshIcon from '@/material-icons/400-24px/refresh.svg?react';
import VolumeOffIcon from '@/material-icons/400-24px/volume_off.svg?react';

const messages = defineMessages({
  domainMute: {
    id: 'account.menu.mute_domain',
    defaultMessage: 'Mute {domain}',
  },
  domainUnmute: {
    id: 'account.menu.unmute_domain',
    defaultMessage: 'Unmute {domain}',
  },
  muteDecorations: {
    id: 'account.menu.mute_decorations',
    defaultMessage: "Hide {name}'s decorations",
  },
  adminBlockDecorations: {
    id: 'account.menu.admin_block_decorations',
    defaultMessage: "Hide {name}'s decorations for everyone",
  },
  adminBlockDomainDecorations: {
    id: 'account.menu.admin_block_domain_decorations',
    defaultMessage: 'Block decorations from {domain}',
  },
  refetchProfile: {
    id: 'account.menu.refetch_profile',
    defaultMessage: 'Refresh profile data',
  },
  muteReactions: {
    id: 'account.menu.mute_reactions',
    defaultMessage: "Don't receive reactions from {name}",
  },
  muteDomainReactions: {
    id: 'account.menu.mute_domain_reactions',
    defaultMessage: "Don't receive reactions from {domain}",
  },
  sensitizeMedia: {
    id: 'account.menu.sensitize_media',
    defaultMessage: "Always mark {name}'s media as sensitive",
  },
  unsensitizeMedia: {
    id: 'account.menu.unsensitize_media',
    defaultMessage: "Stop marking {name}'s media as sensitive",
  },
  sensitizeMediaDone: {
    id: 'account.menu.sensitize_media_done',
    defaultMessage:
      "{name}'s media will be marked as sensitive in posts loaded from now on",
  },
  unsensitizeMediaDone: {
    id: 'account.menu.unsensitize_media_done',
    defaultMessage:
      "{name}'s media will no longer be forced sensitive in posts loaded from now on",
  },
  muteDecorationsDone: {
    id: 'account.menu.mute_decorations_done',
    defaultMessage: "{name}'s decorations are now hidden",
  },
  muteReactionsDone: {
    id: 'account.menu.mute_reactions_done',
    defaultMessage: 'You will no longer receive reactions from {name}',
  },
  muteDomainReactionsDone: {
    id: 'account.menu.mute_domain_reactions_done',
    defaultMessage: 'You will no longer receive reactions from {domain}',
  },
});

interface SharlayanMenuContext {
  account: Account;
  relationship?: Relationship;
  dispatch: AppDispatch;
  intl: ReturnType<typeof useIntl>;
  signedIn: boolean;
  isRemote: boolean;
  remoteDomain: string | null | undefined;
}

export function sharlayanRefetchProfileItems({
  account,
  dispatch,
  intl,
  signedIn,
  isRemote,
}: SharlayanMenuContext): MenuItem[] {
  if (!isRemote || !signedIn) {
    return [];
  }

  return [
    {
      text: intl.formatMessage(messages.refetchProfile),
      action: () => {
        dispatch(refetchAccount(account.id));
      },
      icon: RefreshIcon,
    },
  ];
}

export function sharlayanDomainMuteItems({
  account,
  relationship,
  dispatch,
  intl,
  remoteDomain,
}: SharlayanMenuContext): MenuItem[] {
  if (!remoteDomain) {
    return [];
  }

  return [
    {
      text: intl.formatMessage(
        relationship?.domain_muting
          ? messages.domainUnmute
          : messages.domainMute,
        { domain: remoteDomain },
      ),
      action: () => {
        if (relationship?.domain_muting) {
          dispatch(unmuteDomain(remoteDomain));
        } else {
          dispatch(initDomainMuteModal(account));
        }
      },
      dangerous: true,
      icon: VolumeOffIcon,
      iconId: 'domain-mute',
    },
  ];
}

export function sharlayanMediaSensitizationItems({
  account,
  relationship,
  dispatch,
  intl,
}: SharlayanMenuContext): MenuItem[] {
  const sensitizing = relationship?.sensitizing_media ?? false;
  const url = `v1/accounts/${account.id}/media_sensitization` as const;

  return [
    {
      text: intl.formatMessage(
        sensitizing ? messages.unsensitizeMedia : messages.sensitizeMedia,
        { name: account.username },
      ),
      action: () => {
        (sensitizing
          ? apiRequestDelete<ApiRelationshipJSON>(url)
          : apiRequestPost<ApiRelationshipJSON>(url)
        )
          .then((updated) => {
            dispatch(fetchRelationshipsSuccess({ relationships: [updated] }));
            dispatch(
              showAlert({
                message: sensitizing
                  ? messages.unsensitizeMediaDone
                  : messages.sensitizeMediaDone,
                values: { name: account.username },
              }),
            );
          })
          .catch((error: unknown) => dispatch(showAlertForError(error)));
      },
    },
  ];
}

export function sharlayanReactionMuteItems({
  account,
  dispatch,
  intl,
  remoteDomain,
}: SharlayanMenuContext): MenuItem[] {
  const items: MenuItem[] = [];

  if (
    avatarDecorationsEnabled &&
    showAvatarDecorations &&
    account.avatar_decorations.length > 0
  ) {
    items.push(null, {
      text: intl.formatMessage(messages.muteDecorations, {
        name: account.username,
      }),
      action: () => {
        apiRequestPost('v1/avatar_decoration_mutes', {
          account_id: account.id,
        })
          .then(() =>
            dispatch(
              showAlert({
                message: messages.muteDecorationsDone,
                values: { name: account.username },
              }),
            ),
          )
          .catch((error: unknown) => dispatch(showAlertForError(error)));
      },
    });
  }

  items.push(null, {
    text: intl.formatMessage(messages.muteReactions, {
      name: account.username,
    }),
    action: () => {
      void dispatch(createReactionMute({ account_id: account.id })).then(
        (result) => {
          if (isFulfilled(result)) {
            dispatch(
              showAlert({
                message: messages.muteReactionsDone,
                values: { name: account.username },
              }),
            );
          }

          return result;
        },
      );
    },
  });

  if (remoteDomain && !account.invalid_handle) {
    items.push({
      text: intl.formatMessage(messages.muteDomainReactions, {
        domain: remoteDomain,
      }),
      action: () => {
        void dispatch(createReactionMute({ domain: remoteDomain })).then(
          (result) => {
            if (isFulfilled(result)) {
              dispatch(
                showAlert({
                  message: messages.muteDomainReactionsDone,
                  values: { domain: remoteDomain },
                }),
              );
            }

            return result;
          },
        );
      },
    });
  }

  return items;
}

export function sharlayanAdminAccountDecorationItems({
  account,
  intl,
}: SharlayanMenuContext): MenuItem[] {
  if (!avatarDecorationsEnabled || account.avatar_decorations.length === 0) {
    return [];
  }

  return [
    {
      text: intl.formatMessage(messages.adminBlockDecorations, {
        name: account.username,
      }),
      href: `/admin/accounts/${account.id}?block_decorations=1`,
      dangerous: true,
    },
  ];
}

export function sharlayanAdminDomainDecorationItems({
  intl,
  remoteDomain,
}: SharlayanMenuContext): MenuItem[] {
  if (!avatarDecorationsEnabled || !remoteDomain) {
    return [];
  }

  return [
    {
      text: intl.formatMessage(messages.adminBlockDomainDecorations, {
        domain: remoteDomain,
      }),
      href: `/admin/avatar_decoration_domain_blocks`,
      dangerous: true,
    },
  ];
}
