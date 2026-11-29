import { Map as ImmutableMap, List as ImmutableList, fromJS } from 'immutable';

import { LOCAL_SETTING_IMPORT } from 'flavours/glitch/actions/local_settings';
import { showInstanceInfo, useMyArchive } from 'flavours/glitch/initial_state';
import { STATUS_ACTION_BAR_DEFAULT_HIDDEN } from 'flavours/glitch/features/status_action_bar/items';
import { roleplayMode } from 'flavours/glitch/sharlayan/roleplay';

export const sharlayanLocalSettingsDefaults = ImmutableMap({
  side_arm: 'none',
  side_arm_reply_mode: 'restrict',
  always_show_spoilers_field: false,
  show_content_type_choice: false,
  content_warnings: ImmutableMap({
    filter: null,
    shared_state: false,
  }),
  zoom_emojis_on_hover: true,
  mention_reblogger: false,
  hide_mfm_compose_hint: false,
  hide_compose_language: roleplayMode,
  show_clip_choice: !roleplayMode,
  show_schedule_button: !roleplayMode,
  show_draft_button: false,
  show_reaction_acceptance: false,
  show_follow_list_bio: true,
  show_others_online_status: false,
  hide_timeline_account_handle: false,
  show_instance_info: showInstanceInfo === true,
  show_instance_info_local: false,
  inline_compose_timelines: roleplayMode,
  inline_compose_expand_on_click: false,
  disable_inline_compose_reply_modal: false,
  disable_mobile_reply_modal: true,
  floating_compose_button: false,
  use_publish_toot: false,
  deck_unpinned_column_width: 350,
  content_font_size: 'medium',
  sensitive_emoji_display: 'show',
  use_my_archive: useMyArchive,
  sync_to_server: false,
  synced_at: null,
  collapsed: ImmutableMap({
    enabled: false,
    auto: ImmutableMap({
      all: false,
      notifications: true,
      lengthy: true,
      reblogs: false,
      replies: false,
      media: false,
      quotes: false,
      character_limit: '',
      height: 400,
    }),
    show_action_bar: true,
  }),
  media: ImmutableMap({
    no_autoplay_gifv: false,
    no_autoplay_avatar_decorations: false,
  }),
  pages: ImmutableMap({
    show_activity: true,
    show_report: true,
  }),
  navigation_panel: ImmutableMap({
    mobile_local_timeline: false,
    order: ImmutableList(),
    hidden: ImmutableMap(),
  }),
  status_action_bar: ImmutableMap({
    order: ImmutableList(),
    hidden: ImmutableMap(STATUS_ACTION_BAR_DEFAULT_HIDDEN.map(key => [key, true])),
  }),
});

const mergeImported = (current, incoming) => {
  if (ImmutableMap.isMap(current) && ImmutableMap.isMap(incoming)) {
    return incoming.reduce((result, value, key) => result.set(key, mergeImported(result.get(key), value)), current);
  }

  return incoming;
};

const importSettings = (state, settings) => {
  const incoming = fromJS(settings);

  if (!ImmutableMap.isMap(incoming)) {
    return state;
  }

  return mergeImported(state, incoming.delete('use_my_archive').delete('synced_at'));
};

export function sharlayanLocalSettingsReducer(state, action) {
  switch (action.type) {
  case LOCAL_SETTING_IMPORT:
    return importSettings(state, action.settings);
  default:
    return state;
  }
}
