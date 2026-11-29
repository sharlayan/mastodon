import { Map as ImmutableMap, List as ImmutableList, fromJS } from 'immutable';

import localSettings from 'flavours/glitch/reducers/local_settings';
import { showInstanceInfo, useMyArchive } from 'flavours/glitch/initial_state';
import { roleplayMode } from 'flavours/glitch/sharlayan/roleplay';

import { sharlayanLocalSettingsDefaults } from '../defaults';

const initial = () => localSettings(undefined, { type: '@@INIT' });

describe('sharlayan local_settings defaults', () => {
  it('merges every Sharlayan default into the reducer initial state', () => {
    const state = initial();

    expect(state.get('show_follow_list_bio')).toBe(true);
    expect(state.get('show_others_online_status')).toBe(false);
    expect(state.get('show_instance_info')).toBe(showInstanceInfo === true);
    expect(state.get('inline_compose_timelines')).toBe(roleplayMode);
    expect(state.get('inline_compose_expand_on_click')).toBe(false);
    expect(state.get('disable_inline_compose_reply_modal')).toBe(false);
    expect(state.get('disable_mobile_reply_modal')).toBe(true);
    expect(state.get('floating_compose_button')).toBe(false);
    expect(state.get('use_publish_toot')).toBe(false);
    expect(state.get('deck_unpinned_column_width')).toBe(350);
    expect(state.get('content_font_size')).toBe('medium');
    expect(state.get('sensitive_emoji_display')).toBe('show');
    expect(state.get('use_my_archive')).toBe(useMyArchive);
    expect(state.get('hide_compose_language')).toBe(false);
    expect(state.get('hide_mfm_compose_hint')).toBe(false);
    expect(state.get('show_clip_choice')).toBe(true);
    expect(state.get('show_schedule_button')).toBe(true);
    expect(state.get('mention_reblogger')).toBe(false);
    expect(state.get('zoom_emojis_on_hover')).toBe(true);
    expect(state.get('sync_to_server')).toBe(false);
    expect(state.get('synced_at')).toBe(null);
    expect(state.getIn(['collapsed', 'enabled'])).toBe(false);
    expect(state.getIn(['collapsed', 'auto', 'notifications'])).toBe(true);
    expect(state.getIn(['collapsed', 'auto', 'lengthy'])).toBe(true);
    expect(state.getIn(['collapsed', 'auto', 'character_limit'])).toBe('');
    expect(state.getIn(['collapsed', 'auto', 'height'])).toBe(400);
    expect(state.getIn(['collapsed', 'show_action_bar'])).toBe(true);
  });

  it('deep-merges nested defaults without dropping or changing upstream defaults', () => {
    const state = initial();

    expect(state.getIn(['media', 'no_autoplay_gifv'])).toBe(false);
    expect(state.getIn(['media', 'no_autoplay_avatar_decorations'])).toBe(false);
    expect(state.getIn(['media', 'letterbox'])).toBe(true);
    expect(state.getIn(['media', 'pop_in_position'])).toBe('right');
    expect(state.get('navigation_panel')).toEqual(
      ImmutableMap({ order: ImmutableList(), hidden: ImmutableMap(), mobile_local_timeline: false }),
    );
    expect(state.get('status_action_bar')).toEqual(
      ImmutableMap({
        order: ImmutableList(),
        hidden: ImmutableMap({ clip: true, quote: true }),
      }),
    );
    expect(state.get('side_arm')).toBe('none');
    expect(state.get('side_arm_reply_mode')).toBe('restrict');
    expect(state.getIn(['content_warnings', 'shared_state'])).toBe(false);
    expect(state.getIn(['status_icons', 'visibility'])).toBe(true);
  });

  it('stores the shared width for the unpinned deck column', () => {
    const state = localSettings(initial(), {
      type: 'LOCAL_SETTING_CHANGE',
      key: ['deck_unpinned_column_width'],
      value: 520,
    });

    expect(state.get('deck_unpinned_column_width')).toBe(520);
  });

  it('applies LOCAL_SETTING_IMPORT via the Sharlayan reducer branch', () => {
    const state = localSettings(initial(), {
      type: 'LOCAL_SETTING_IMPORT',
      settings: { use_publish_toot: true, media: { no_autoplay_gifv: true }, navigation_panel: { mobile_local_timeline: true } },
    });

    expect(state.get('use_publish_toot')).toBe(true);
    expect(state.getIn(['navigation_panel', 'mobile_local_timeline'])).toBe(true);
    expect(state.getIn(['media', 'no_autoplay_gifv'])).toBe(true);
    expect(state.getIn(['media', 'letterbox'])).toBe(true);
  });

  it('replaces imported lists and keeps account-derived values on LOCAL_SETTING_IMPORT', () => {
    const before = localSettings(initial(), {
      type: 'LOCAL_SETTING_CHANGE',
      key: ['navigation_panel', 'order'],
      value: ImmutableList(['a', 'b']),
    });
    const state = localSettings(before, {
      type: 'LOCAL_SETTING_IMPORT',
      settings: {
        navigation_panel: { order: ['b', 'a'], hidden: { a: true } },
        status_action_bar: { order: ['reply', 'reblog'] },
        use_my_archive: !useMyArchive,
        synced_at: '2020-01-01T00:00:00Z',
      },
    });

    expect(state.getIn(['navigation_panel', 'order'])).toEqual(ImmutableList(['b', 'a']));
    expect(state.getIn(['navigation_panel', 'hidden'])).toEqual(ImmutableMap({ a: true }));
    expect(state.getIn(['status_action_bar', 'order'])).toEqual(ImmutableList(['reply', 'reblog']));
    expect(state.getIn(['status_action_bar', 'hidden'])).toEqual(ImmutableMap({ clip: true, quote: true }));
    expect(state.get('use_my_archive')).toBe(useMyArchive);
    expect(state.get('synced_at')).toBe(null);
  });

  it('prefers a stored local instance badge setting over the server seed', () => {
    const storedValue = showInstanceInfo !== true;
    const state = localSettings(initial(), {
      type: 'STORE_HYDRATE',
      state: fromJS({ local_settings: { show_instance_info: storedValue, navigation_panel: { mobile_local_timeline: true } } }),
    });

    expect(state.get('show_instance_info')).toBe(storedValue);
    expect(state.getIn(['navigation_panel', 'mobile_local_timeline'])).toBe(true);
  });

  it('prefers the account archive preference over a stored browser value', () => {
    const state = localSettings(initial(), {
      type: 'STORE_HYDRATE',
      state: fromJS({ local_settings: { use_my_archive: !useMyArchive } }),
    });

    expect(state.get('use_my_archive')).toBe(useMyArchive);
  });

  it('exposes the defaults map for registry consumers', () => {
    expect(sharlayanLocalSettingsDefaults.get('sync_to_server')).toBe(false);
  });
});
