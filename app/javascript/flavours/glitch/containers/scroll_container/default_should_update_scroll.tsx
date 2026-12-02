import type { ShouldUpdateScroll } from 'scroll-behavior';

import { getShouldLockBodyScroll } from '@/flavours/glitch/hooks/useBodyScrollLock';
import { store } from '@/flavours/glitch/store';
import type { MastodonLocation } from 'flavours/glitch/components/router';

export type ShouldUpdateScrollFn = ShouldUpdateScroll<MastodonLocation>;

/**
 * ScrollBehavior will automatically scroll to the top on navigations
 * or restore saved scroll positions, but on some location changes we
 * need to prevent this.
 */

const CHAT_SCREEN = /^\/chat(\/|$)/;

const searchedMessage = (location: MastodonLocation | null) =>
  (location?.state as { chatMessageId?: unknown } | null | undefined)
    ?.chatMessageId;

export const defaultShouldUpdateScroll: ShouldUpdateScrollFn = (
  prevLocation,
  location,
) => {
  const shouldUpdateScroll = !getShouldLockBodyScroll(store.getState());

  if (
    prevLocation &&
    CHAT_SCREEN.test(location.pathname) &&
    prevLocation.pathname === location.pathname &&
    prevLocation.search === location.search &&
    searchedMessage(prevLocation) !== undefined &&
    searchedMessage(location) === undefined
  )
    return false;

  if (
    shouldUpdateScroll &&
    (prevLocation
      ? location.pathname === '/chat' &&
        prevLocation.pathname !== location.pathname
      : CHAT_SCREEN.test(location.pathname))
  )
    return [0, 0];

  return shouldUpdateScroll;
};
