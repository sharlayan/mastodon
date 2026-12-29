# frozen_string_literal: true

class Api::MisskeyCompat::NotesController < Api::MisskeyCompat::BaseController
  include Api::AccountRateLimit
  include Api::InteractionPoliciesConcern

  class NoSuchReplyTargetError < StandardError; end
  class CannotReplyToSpecifiedVisibilityNoteError < StandardError; end
  class NoSuchRenoteTargetError < StandardError; end
  class CannotReRenoteError < StandardError; end
  class RenoteTargetBlockedError < StandardError; end
  class CannotRenoteDueToVisibilityError < StandardError; end

  class InvalidParamError < StandardError
    attr_reader :param, :reason

    def initialize(param, reason)
      @param = param
      @reason = reason
      super("#{param} #{reason}")
    end
  end

  SPECIFIED_REPLY_VISIBILITY_ERROR = 'Cannot reply to a specified note with broader visibility'

  TIMELINE_SCAN_LIMIT = 1_000
  TIMELINE_BATCH_SIZE = 100
  TIMELINE_MIN_BATCH_SIZE = 20
  RELATED_NOTE_SCAN_LIMIT = 1_000
  PARTIAL_BULK_MAX_IDS = 100
  SCALAR_ID_PARAMS = %i(noteId replyId renoteId draftId).freeze
  OPTIONAL_AUTHENTICATION_ACTIONS = %i(index show show_partial_bulk children replies conversation renotes note_reactions featured clips).freeze

  prohibits_moved_accounts :create, :drafts_list, :drafts_create, :drafts_delete, :drafts_update, :drafts_count,
                           :favorites_create, :polls_vote, :reactions_create
  requires_write_scope :unrenote, :thread_muting_create, :thread_muting_delete,
                       :reactions_create, :reactions_delete, :create, :update,
                       :scheduled_cancel, :drafts_create, :drafts_update, :drafts_delete,
                       :destroy, :favorites_create,
                       :favorites_delete, :polls_vote

  requires_misskey_permission 'read:account', :timeline, :local_timeline, :hybrid_timeline, :global_timeline,
                              :mentions, :state, :search, :search_by_tag, :translate, :scheduled_list,
                              :drafts_list, :drafts_count, :polls_recommendation
  requires_misskey_permission 'read:account', *OPTIONAL_AUTHENTICATION_ACTIONS
  requires_misskey_permission 'read:favorites', :my_favorites
  requires_misskey_permission 'write:notes', :unrenote, :create, :update, :scheduled_cancel, :destroy
  requires_misskey_permission 'write:account', :thread_muting_create, :thread_muting_delete
  requires_misskey_permission 'write:account', :drafts_create, :drafts_update, :drafts_delete
  requires_misskey_permission 'write:reactions', :reactions_create, :reactions_delete
  requires_misskey_permission 'write:favorites', :favorites_create, :favorites_delete
  requires_misskey_permission 'write:votes', :polls_vote

  USER_ACTIONS = %i(
    timeline hybrid_timeline mentions my_favorites
    create update destroy state search search_by_tag translate unrenote
    scheduled_list scheduled_cancel drafts_list drafts_count drafts_create drafts_update drafts_delete
    reactions_create reactions_delete
    thread_muting_create thread_muting_delete
    favorites_create favorites_delete polls_vote polls_recommendation
  ).freeze

  before_action :require_user!, only: USER_ACTIONS + %i(local_timeline global_timeline)
  before_action :require_user_if_authenticated!, only: OPTIONAL_AUTHENTICATION_ACTIONS
  before_action :enforce_reaction_rate_limit!, only: %i(reactions_create reactions_delete)
  before_action :enforce_status_draft_rate_limit!, only: %i(drafts_list drafts_count drafts_create drafts_update drafts_delete)
  before_action :reject_compound_id_params!
  before_action :set_note, only: [:show, :children, :replies, :conversation, :renotes, :unrenote, :destroy, :state, :translate, :reactions_create, :reactions_delete, :note_reactions, :thread_muting_create, :thread_muting_delete, :favorites_create, :favorites_delete, :polls_vote, :clips]
  before_action :require_note_page_access!, only: [:show, :children, :replies, :conversation, :renotes, :note_reactions, :clips]

  rescue_from InvalidParamError do |e|
    render_invalid_param(e.param, e.reason)
  end

  def index
    return if current_account.nil? && rate_limited?(:misskey_compat_api)

    feed = public_feed(local: ActiveModel::Type::Boolean.new.cast(params[:local]), only_media: timeline_with_files?)
    render_notes(filtered_timeline([feed], timeline_pagination_limit) { |status| global_note_filters_match?(status) })
  end

  def timeline
    render_notes filtered_timeline([HomeFeed.new(current_account)], timeline_pagination_limit)
  end

  def local_timeline
    return if invalid_timeline_file_replies?(:local)

    render_notes filtered_timeline([public_feed(local: true, only_media: timeline_with_files?)], timeline_pagination_limit, filter_replies: true)
  end

  def hybrid_timeline
    return if invalid_timeline_file_replies?(:hybrid)
    return render_notes([]) unless hybrid_timeline_available?

    feeds = [HomeFeed.new(current_account), public_feed(local: true, only_media: timeline_with_files?)]
    render_notes filtered_timeline(feeds, timeline_pagination_limit, filter_replies: true)
  end

  def global_timeline
    render_notes filtered_timeline([public_feed(only_media: timeline_with_files?)], timeline_pagination_limit)
  end

  def show
    return if current_account.nil? && rate_limited?(:misskey_compat_api)

    @note = MisskeyCompat::ThreadResolveService.new.call(@note, on_behalf_of: current_account)
    render json: serialize(@note)
  end

  def show_partial_bulk
    return if current_account.nil? && rate_limited?(:misskey_compat_api)

    ids = params[:noteIds]
    return render_invalid_param('#/properties/noteIds', 'must be array') unless ids.is_a?(Array)
    return render_invalid_param('#/properties/noteIds', 'must NOT have fewer than 1 items') if ids.empty?
    return render_invalid_param('#/properties/noteIds', "must NOT have more than #{PARTIAL_BULK_MAX_IDS} items") if ids.size > PARTIAL_BULK_MAX_IDS
    return render_invalid_param('#/properties/noteIds/items/type', 'must be string') unless ids.all?(String)

    statuses = Status.where(id: ids.grep(/\A\d+\z/).uniq).includes(:account, :mentions, :media_attachments).to_a
    context = MisskeyCompat::SerializationContext.new(current_account: current_account).prime_relations(statuses)
    statuses.select! { |status| context.visible?(status) }
    statuses = filter_local_status_page_access(statuses)
    context.prime_reactions(statuses)

    render json: statuses.map { |status| MisskeyCompat::NoteSerializer.serialize_reaction_diff(status, context: context) }
  end

  def children
    statuses = Status.arel_table
    attachments = MediaAttachment.arel_table
    contentful = statuses[:text].not_eq('').or(statuses[:poll_id].not_eq(nil)).or(attachments[:id].not_eq(nil))
    replies = Status.where(in_reply_to_id: @note.id).reorder(nil).select(:id)
    reblogs = Status.where(reblog_of_id: @note.id).left_joins(:media_attachments).where(contentful).reorder(nil).select(:id)
    quotes = Status.joins(:quote).left_joins(:media_attachments).merge(Quote.accepted.where(quoted_status_id: @note.id)).where(contentful).reorder(nil).select(:id)
    candidate_ids = [replies, reblogs, quotes].map(&:arel).reduce { |union, query| Arel::Nodes::Union.new(union, query) }
    candidates = Arel::Table.new('candidate_statuses')
    join = statuses.join(Arel::Nodes::As.new(candidate_ids, candidates)).on(statuses[:id].eq(candidates[:id])).join_sources
    scope = Status.joins(join)
    render_related_notes scope
  end

  def replies
    scope = Status.where(in_reply_to_id: @note.id)
    render_visible_notes paginate_notes(scope)
  end

  def conversation
    return if (offset = offset_param).nil?

    limit = pagination_limit(default: 10, max: 100)
    statuses = @note.ancestors(limit + offset, current_account).reverse
    statuses = filter_local_status_page_access(statuses.drop(offset).first(limit))
    render json: serialize_collection(statuses)
  end

  def renotes
    scope = Status.where(reblog_of_id: @note.id).or(Status.where(id: accepted_quote_status_ids))
    render_related_notes scope
  end

  def unrenote
    quote_status_ids = Quote.where(account_id: current_account.id, quoted_status_id: @note.id, state: %i(accepted pending)).select(:status_id)
    scope = Status.where(account_id: current_account.id, reblog_of_id: @note.id)
      .or(Status.where(account_id: current_account.id, id: quote_status_ids))
    scope.reorder(nil).find_each do |status|
      RemoveStatusService.new.call(status)
    end
    head 204
  end

  def note_reactions
    scope = @note.status_reactions.joins(:account).merge(Account.without_suspended)
    scope = scope.merge(Account.not_excluded_by_account(current_account)) if current_account
    scope = scope.includes(:account, :custom_emoji).order(id: :desc)
    scope = scope.where(name: reaction_type_name(params[:type])) if params[:type].present?
    scope = scope.where(id: ...(until_id.to_i)) if until_id.present?
    scope = scope.where('status_reactions.id > ?', since_id.to_i) if since_id.present?
    reactions = scope.limit(pagination_limit(default: 10, max: 100))

    render json: reactions.map { |reaction| serialize_note_reaction(reaction) }
  end

  def thread_muting_create
    conversation = @note.conversation
    render_error('No such note', 'NO_SUCH_NOTE', 404) and return if conversation.nil?

    muting = current_account.mute_conversation!(conversation)
    return render_error('You are already muting that thread', 'ALREADY_MUTING', 400, id: 'c146e22d-1141-4b31-b28d-176371014d18') unless muting.previously_new_record?

    head 204
  end

  def thread_muting_delete
    conversation = @note.conversation
    render_error('No such note', 'NO_SUCH_NOTE', 404) and return if conversation.nil?

    current_account.unmute_conversation!(conversation)
    head 204
  end

  def state
    render json: {
      isFavorited: current_account.favourited?(@note),
      isMutedThread: @note.conversation.present? && current_account.muting_conversation?(@note.conversation),
      isRenoted: current_account.reblogged?(@note),
    }
  end

  def translate
    render_error('Translation is not available', 'UNAVAILABLE', 400) and return unless TranslationService.configured?

    translation = TranslateStatusService.new.call(@note, target_language)
    render json: { sourceLang: translation.detected_source_language, text: html_to_text(translation.content) }
  rescue TranslationService::NotConfiguredError, Mastodon::NotPermittedError
    render_error('Translation is not available', 'UNAVAILABLE', 400)
  rescue TranslationService::Error
    render_error('Translation failed', 'TRANSLATION_FAILED', 500)
  end

  def reactions_create
    reaction = params[:reaction].to_s
    render_error('reaction required', 'INVALID_PARAM', 400) and return if reaction.blank?

    normalized = normalize_reaction(reaction)
    return render_error('You have already reacted to that note', 'ALREADY_REACTED', 400) if reaction_exists?(normalized)

    result = ReactService.new.call(current_account, @note, normalized)
    render_error('Reaction could not be registered', 'REACTION_FAILED', 400) and return unless result.is_a?(StatusReaction) && result.persisted?

    head 204
  end

  def reactions_delete
    existing = @note.status_reactions.where(account: current_account).first
    return render_error('You have not reacted to that note', 'NOT_REACTED', 400) if existing.nil?

    UnreactService.new.call(current_account, @note, reaction_key(existing))
    head 204
  end

  def create
    poll = poll_param
    return render_invalid_param('#/properties/poll', 'poll expiration is required') if poll && poll[:expiredAfter].blank? && poll[:expiresAt].blank?

    @note_channel = MisskeyCompat::ChannelNoteTarget.resolve(channel_id: params[:channelId], reply: reply_status, renote: renote_id.present? ? renote_target.proper : nil)
    status = if renote_id.present? && pure_renote_request?
               reaction_acceptance_option if params.key?(:reactionAcceptance)
               @note_channel ? MisskeyCompat::ChannelRenoteService.new.call(current_account, reblog_target, @note_channel) : ReblogService.new.call(current_account, reblog_target)
             else
               with_resolved_media_ids do |media_ids|
                 PostStatusService.new.call(current_account, post_options.merge(media_ids: media_ids))
               end
             end

    return render json: { scheduledNoteId: MisskeyCompat::MiId.encode(status.id) } if status.is_a?(ScheduledStatus)

    render json: { createdNote: serialize(status) }
  rescue MisskeyCompat::ChannelNoteTarget::NoSuchChannelError
    render_error('No such channel', 'NO_SUCH_CHANNEL', 404, id: 'b1653923-5453-4edc-b786-7c4f39bb0bbb')
  rescue MisskeyCompat::ChannelNoteTarget::RenoteOutsideChannelError
    render_error('Cannot renote outside of channel', 'CANNOT_RENOTE_OUTSIDE_OF_CHANNEL', 400, id: '33510210-8452-094c-6227-4a6c05d99f00')
  rescue NoSuchReplyTargetError
    render_error('No such reply target', 'NO_SUCH_REPLY_TARGET', 404)
  rescue CannotReplyToSpecifiedVisibilityNoteError
    render_error(SPECIFIED_REPLY_VISIBILITY_ERROR, 'CANNOT_REPLY_TO_SPECIFIED_VISIBILITY_NOTE_WITH_EXTENDED_VISIBILITY', 400, id: 'ed940410-535c-4d5e-bfa3-af798671e93c')
  rescue NoSuchRenoteTargetError
    render_error('No such renote target', 'NO_SUCH_RENOTE_TARGET', 404, id: 'b5c90186-4ab0-49c8-9bba-a1f76c282ba4')
  rescue CannotReRenoteError
    render_error('You can not Renote a pure Renote', 'CANNOT_RENOTE_TO_A_PURE_RENOTE', 400, id: 'fd4cc33e-2a37-48dd-99cc-9b806eb2031a')
  rescue RenoteTargetBlockedError
    render_error('You have been blocked by this user', 'YOU_HAVE_BEEN_BLOCKED', 400, id: 'b390d7e1-8a5e-46ed-b625-06271cafd3d3')
  rescue CannotRenoteDueToVisibilityError
    render_error('You can not Renote due to target visibility', 'CANNOT_RENOTE_DUE_TO_VISIBILITY', 400, id: 'be9529e9-fe72-4de0-ae43-0b363c4938af')
  rescue ActiveRecord::RecordNotFound
    render_error('No such note', 'NO_SUCH_NOTE', 404)
  rescue Mastodon::NotPermittedError
    render_error('Forbidden', 'ACCESS_DENIED', 403)
  rescue MisskeyCompat::DriveFileResolver::NoSuchFileError
    render_error('No such file', 'NO_SUCH_FILE', 404)
  rescue MisskeyCompat::DriveFileResolver::AmbiguousFileError
    render_invalid_param('#/properties/fileIds', 'ambiguous file id')
  end

  def update
    note = Status.find_by(id: params[:noteId])
    render_error('No such note', 'NO_SUCH_NOTE', 404) and return if note.nil? || note.account_id != current_account.id

    with_resolved_media_ids(status: note) do |media_ids|
      UpdateStatusService.new.call(note, current_account.id, update_options.merge(media_ids: media_ids))
    end
    head 204
  rescue Mastodon::NotPermittedError
    render_error('Forbidden', 'ACCESS_DENIED', 403)
  rescue MisskeyCompat::DriveFileResolver::NoSuchFileError
    render_error('No such file', 'NO_SUCH_FILE', 404)
  rescue MisskeyCompat::DriveFileResolver::AmbiguousFileError
    render_invalid_param('#/properties/fileIds', 'ambiguous file id')
  end

  def scheduled_list
    return if (offset = offset_param).nil?

    scope = current_account.scheduled_statuses.includes(media_attachments: { drive_file: :custom_name }).order(id: :desc)
    scheduled = scope.limit(pagination_limit).offset(offset).to_a

    render json: scheduled.map { |scheduled_status| serialize_scheduled(scheduled_status) }
  end

  def scheduled_cancel
    scheduled = current_account.scheduled_statuses.find_by(id: params[:draftId])
    render_error('No such note', 'NO_SUCH_NOTE', 404) and return if scheduled.nil?

    scheduled.destroy!
    head 204
  end

  def drafts_list
    scope = current_account.status_drafts.within_data_limit.includes(media_attachments: { drive_file: :custom_name }).order(id: :desc)
    scope = scope.where(id: ...(until_id.to_i)) if until_id.present?
    scope = scope.where('status_drafts.id > ?', since_id.to_i) if since_id.present?
    scope = apply_compat_date_range(scope)
    scope = scope.none if ActiveModel::Type::Boolean.new.cast(params[:scheduled])
    drafts = scope.limit(pagination_limit(default: StatusDraft::LIST_LIMIT, max: StatusDraft::LIST_LIMIT)).to_a
    statuses_by_id = draft_reference_statuses(drafts)
    context = MisskeyCompat::SerializationContext.for(statuses_by_id.values, current_account: current_account)

    render json: drafts.map { |draft| serialize_draft(draft, statuses_by_id: statuses_by_id, context: context) }
  end

  def drafts_count
    render json: current_account.status_drafts.within_data_limit.count
  end

  def drafts_create
    return unless draft_references_valid?

    validate_draft_params!

    with_resolved_media_ids do |media_ids|
      draft = current_account.status_drafts.build(data: misskey_draft_data)
      save_draft_with_media!(draft, media_ids)
      render json: { createdDraft: serialize_draft(draft) }
    end
  rescue ActiveRecord::RecordInvalid => e
    render_draft_validation_error(e)
  rescue MisskeyCompat::DriveFileResolver::NoSuchFileError
    render_error('No such file', 'NO_SUCH_FILE', 404)
  rescue MisskeyCompat::DriveFileResolver::AmbiguousFileError
    render_invalid_param('#/properties/fileIds', 'ambiguous file id')
  end

  def drafts_update
    draft = current_account.status_drafts.find_by(id: params[:draftId])
    return render_error('No such draft', 'NO_SUCH_NOTE_DRAFT', 404) if draft.nil?
    return unless draft_references_valid?

    validate_draft_params!

    draft.data = misskey_draft_data(existing: draft.data)

    unless params.key?(:fileIds)
      current_account.with_lock { draft.save! }
      return render json: { updatedDraft: serialize_draft(draft) }
    end

    with_resolved_media_ids do |media_ids|
      save_draft_with_media!(draft, media_ids)
      render json: { updatedDraft: serialize_draft(draft) }
    end
  rescue MisskeyCompat::DriveFileResolver::NoSuchFileError
    render_error('No such file', 'NO_SUCH_FILE', 404)
  rescue MisskeyCompat::DriveFileResolver::AmbiguousFileError
    render_invalid_param('#/properties/fileIds', 'ambiguous file id')
  end

  def drafts_delete
    draft = current_account.status_drafts.find_by(id: params[:draftId])
    return render_error('No such draft', 'NO_SUCH_NOTE_DRAFT', 404) if draft.nil?

    draft.destroy!
    head 204
  end

  def destroy
    render_error('Forbidden', 'ACCESS_DENIED', 403) and return unless @note.account_id == current_account.id

    RemoveStatusService.new.call(@note)
    head 204
  end

  def mentions
    mentioned = Status.joins(:mentions).where(mentions: { account_id: current_account.id })
    scope = mentioned.where(mentions: { silent: false }).or(mentioned.where(visibility: %i(direct limited)))
      .not_excluded_by_account(current_account)
      .joins(:account).merge(Account.without_suspended)
    scope = scope.where(visibility: mention_visibilities) if params[:visibility].present?
    scope = scope.where(account_id: current_account.following.select(:id)).or(scope.where(account_id: current_account.id)) if ActiveModel::Type::Boolean.new.cast(params[:following])
    render_notes scope.to_a_paginated_by_id(pagination_limit, max_id: until_id, since_id: since_id)
  end

  def featured
    return render json: [] unless Setting.trends

    scope = Trends.statuses.query.allowed
    scope = scope.filtered_for(current_account) if current_account
    statuses = scope.limit(100).to_a
    statuses.select! { |status| status.id < until_id.to_i } if until_id.present?

    render_notes statuses.first(pagination_limit(default: 10, max: 100))
  end

  def search
    query = params[:query].to_s.strip
    return render json: [] if query.length < 2
    return if rate_limited?(:misskey_compat_api)

    like = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
    scope = Status.where(visibility: [:public, :unlisted])
      .not_excluded_by_account(current_account)
      .joins(:account).merge(Account.without_suspended)
      .where('statuses.text ILIKE ?', like)
    render_notes scope.to_a_paginated_by_id(pagination_limit, max_id: until_id, since_id: since_id)
  end

  def search_by_tag
    tag = Tag.find_normalized(params[:tag].to_s)
    return render json: [] if tag.nil?

    statuses = TagFeed.new(tag, current_account, tag_feed_options).get(pagination_limit(default: 10, max: 100), until_id, since_id)
    statuses = statuses.reject(&:reply?) if params[:reply].to_s == 'false'
    render_notes statuses
  end

  def favorites_create
    FavouriteService.new.call(current_account, @note)
    MisskeyAchievement.unlock!(@note.account, 'myNoteFavorited1') unless @note.account_id == current_account.id
    head 204
  end

  def favorites_delete
    UnfavouriteService.new.call(current_account, @note)
    head 204
  end

  def my_favorites
    favourites = current_account.favourites.joins(:status).includes(status: [:account, :mentions]).order(id: :desc)
    favourites = favourites.where(id: ...(until_id.to_i)) if until_id.present?
    favourites = favourites.where('favourites.id > ?', since_id.to_i) if since_id.present?
    favourites = favourites.limit(pagination_limit).to_a

    relations = MisskeyCompat::SerializationContext.new(current_account: current_account).prime_relations(favourites.map(&:status))
    favourites.select! { |fav| relations.visible?(fav.status) }
    statuses = favourites.map(&:status)
    context = MisskeyCompat::SerializationContext.for(statuses, current_account: current_account)

    render json: favourites.map { |fav|
      { id: MisskeyCompat::MiId.encode(fav.id), createdAt: fav.created_at.iso8601, noteId: MisskeyCompat::MiId.encode(fav.status_id), note: MisskeyCompat::NoteSerializer.serialize(fav.status, context: context) }
    }
  end

  def clips
    scope = Clip.public_clips.joins(:clip_statuses).where(clip_statuses: { status_id: @note.id })
    scope = scope.where(id: ...params[:untilId].to_i) if params[:untilId].present?
    scope = scope.where('clips.id > ?', params[:sinceId].to_i) if params[:sinceId].present?
    clips = scope.includes(:account).order(id: :desc).limit(pagination_limit(max: 100)).to_a
    relationships = ClipRelationshipsPresenter.new(clips, current_account&.id)

    render json: clips.map { |clip| MisskeyCompat::ClipSerializer.serialize(clip, current_account: current_account, relationships: relationships) }
  end

  def polls_recommendation
    return if (offset = offset_param).nil?

    scope = Status.where(visibility: [:public, :unlisted])
      .where.not(poll_id: nil)
      .joins(:poll)
      .where('polls.expires_at IS NULL OR polls.expires_at > ?', Time.now.utc)
      .not_excluded_by_account(current_account)
      .joins(:account).merge(Account.without_suspended)
      .where.not(account_id: current_account.id)
      .order(id: :desc)
      .offset(offset)
      .limit(pagination_limit)

    render_notes scope
  end

  def polls_vote
    poll = @note.preloadable_poll
    render_error('No such poll', 'NO_POLL', 404) and return if poll.nil?

    choice = params[:choice]
    raise InvalidParamError.new('#/properties/choice', 'must be integer') unless choice.is_a?(Integer) || (choice.is_a?(String) && choice.match?(/\A\d+\z/))

    VoteService.new.call(current_account, poll, [choice.to_i])
    head 204
  end

  private

  def accepted_quote_status_ids
    Quote.accepted.where(quoted_status_id: @note.id).select(:status_id)
  end

  def render_related_notes(scope)
    upper_id = until_id || snowflake_id_at(params[:untilDate])
    lower_id = since_id || snowflake_id_at(params[:sinceDate])
    forward = lower_id.present? && upper_id.blank?
    scope = scope.where(id: ...(upper_id.to_i)) if upper_id.present?
    scope = scope.where('statuses.id > ?', lower_id.to_i) if lower_id.present?
    limit = pagination_limit(default: 10, max: 100)
    batch_size = [limit * 2, 100].min
    statuses = []
    cursor = nil
    scanned = 0

    while statuses.size < limit && scanned < RELATED_NOTE_SCAN_LIMIT
      batch = scope
      batch = forward ? batch.where('statuses.id > ?', cursor) : batch.where(id: ...cursor) if cursor
      page = batch.reorder(id: forward ? :asc : :desc).limit([batch_size, RELATED_NOTE_SCAN_LIMIT - scanned].min).to_a
      break if page.empty?

      ActiveRecord::Associations::Preloader.new(records: page, associations: [:account, :mentions]).call
      relations = MisskeyCompat::SerializationContext.new(current_account: current_account).prime_relations(page)
      page.each do |status|
        statuses << status if relations.visible?(status) && (!status.local? || local_status_page_accessible?)
        break if statuses.size >= limit
      end

      scanned += page.size
      cursor = page.last.id
      break if page.size < batch_size
    end

    render_notes statuses
  end

  def paginate_notes(scope)
    scope = scope.where(id: ...(until_id.to_i)) if until_id.present?
    scope = scope.where('statuses.id > ?', since_id.to_i) if since_id.present?
    scope.order(id: :desc).limit(pagination_limit(default: 10, max: 100))
  end

  def render_visible_notes(scope)
    candidates = scope.to_a
    relations = MisskeyCompat::SerializationContext.new(current_account: current_account).prime_relations(candidates)
    statuses = filter_local_status_page_access(candidates.select { |status| relations.visible?(status) })
    render json: serialize_collection(statuses)
  end

  def serialize_note_reaction(reaction)
    {
      id: MisskeyCompat::MiId.encode(reaction.id),
      createdAt: reaction.created_at.iso8601,
      user: MisskeyCompat::UserSerializer.serialize(reaction.account),
      type: reaction_type(reaction),
    }
  end

  def reaction_type(reaction)
    custom = reaction.custom_emoji
    return reaction.name if custom.nil?

    host = custom.domain.presence || '.'
    ":#{reaction.name}@#{host}:"
  end

  def reaction_type_name(type)
    name = type.to_s.delete_prefix(':').delete_suffix(':')
    host_separator = name.rindex('@')
    host_separator.nil? ? name : name[0...host_separator]
  end

  def target_language
    lang = params[:targetLang].to_s.presence || I18n.locale.to_s
    lang.split(/[_-]/).first
  end

  def html_to_text(html)
    Nokogiri::HTML5.fragment(html.to_s.gsub(%r{</p><p>}, "\n\n").gsub('<br>', "\n").gsub('<br/>', "\n")).text
  end

  def mention_visibilities
    MisskeyCompat::NoteSerializer::VISIBILITY_MAP.select { |_, visibility| visibility == params[:visibility] }.keys
  end

  def renote_id
    params[:renoteId].presence
  end

  def pure_renote_request?
    params[:text].blank? && params[:cw].nil? && params[:fileIds].blank? && params[:poll].nil? && params[:replyId].blank?
  end

  def reply_status
    return @reply_status if defined?(@reply_status)

    reply_id = params[:replyId].presence
    return @reply_status = nil if reply_id.nil?

    status = Status.find_by(id: reply_id)
    raise NoSuchReplyTargetError if status.nil? || !StatusPolicy.new(current_account, status).reply?

    @reply_status = status
  end

  def renote_target
    return @renote_target if defined?(@renote_target)

    status = Status.find_by(id: renote_id)
    raise NoSuchRenoteTargetError if status.nil?
    raise RenoteTargetBlockedError if renote_target_blocks_requester?(status)
    raise NoSuchRenoteTargetError unless StatusPolicy.new(current_account, status).show?

    @renote_target = status
  end

  def renote_target_blocks_requester?(status)
    status.account_id != current_account.id &&
      !status.direct_visibility? && !status.limited_visibility? &&
      current_account.blocked_by?(status.account)
  end

  def reblog_target
    status = renote_target.proper
    raise CannotRenoteDueToVisibilityError unless StatusPolicy.new(current_account, status).reblog?

    status
  end

  def quoted_status
    return if renote_id.blank?

    status = renote_target
    raise CannotReRenoteError if status.reblog?
    raise CannotRenoteDueToVisibilityError unless StatusPolicy.new(current_account, status).quote?

    status
  end

  def post_options
    quoted = quoted_status
    reply = reply_status

    {
      text: composed_text(status_text),
      content_type: composed_content_type,
      spoiler_text: params[:cw].presence,
      visibility: reply_visibility(reply),
      thread: reply,
      local_only: ActiveModel::Type::Boolean.new.cast(params[:localOnly]),
      quoted_status: quoted,
      quote_approval_policy: quote_approval_policy(current_user.setting_default_quote_policy),
      poll: post_poll_options,
      scheduled_at: scheduled_at_option,
      reaction_acceptance: reaction_acceptance_option,
    }.compact.merge(channel_post_options(quoted))
  end

  def channel_post_options(quoted)
    return { visibility: 'public', local_only: true, misskey_channel_id: @note_channel.id } if @note_channel
    return { local_only: true } if quoted&.local_only?

    {}
  end

  def update_options
    options = {
      text: composed_text(params[:text].to_s),
      content_type: composed_content_type,
      spoiler_text: params[:cw].to_s,
    }
    options[:reaction_acceptance] = reaction_acceptance_option if params.key?(:reactionAcceptance)
    options
  end

  def with_resolved_media_ids(status: nil, &block)
    MisskeyCompat::DriveFileResolver.new.with_resolved(
      account: current_account,
      file_ids: params[:fileIds],
      status: status,
      allow_drive_files: Setting.drive_enabled,
      &block
    )
  end

  def composed_content_type
    mfm_composition_allowed? ? 'text/x-mfm' : 'text/markdown'
  end

  def composed_text(text)
    mfm_composition_allowed? ? text : MfmMarkdownConverter.convert(text)
  end

  def mfm_composition_allowed?
    Setting.mfm_enabled && Setting.mfm_allow_composition
  end

  def scheduled_at_option
    millis_time_param(params[:scheduledAt], '#/properties/scheduledAt')
  end

  def millis_param(value, param)
    return nil if value.blank?
    raise InvalidParamError.new(param, 'must be integer') unless value.is_a?(Numeric) || (value.is_a?(String) && value.match?(/\A-?\d+\z/))

    value.to_i
  end

  def millis_time_param(value, param)
    millis = millis_param(value, param)
    return nil if millis.nil?

    time = Time.at(millis / 1000.0).utc
    raise InvalidParamError.new(param, 'is out of range') unless COMPAT_TIME_RANGE.cover?(time)

    time
  rescue RangeError
    raise InvalidParamError.new(param, 'is out of range')
  end

  def poll_param
    poll = params[:poll]
    return nil if poll.blank?
    raise InvalidParamError.new('#/properties/poll', 'must be object') unless poll.is_a?(ActionController::Parameters)

    choices = poll[:choices]
    raise InvalidParamError.new('#/properties/poll/properties/choices', 'must be array of strings') unless choices.nil? || (choices.is_a?(Array) && choices.all?(String))

    millis_param(poll[:expiredAfter], '#/properties/poll/properties/expiredAfter')
    millis_time_param(poll[:expiresAt], '#/properties/poll/properties/expiresAt')
    poll
  end

  def reaction_acceptance_option
    value = params[:reactionAcceptance]
    return nil if value.nil?

    raise ArgumentError, 'invalid reactionAcceptance' unless Sharlayan::Status::Reactions::REACTION_ACCEPTANCES.include?(value)

    value
  end

  def poll_options
    poll = poll_param
    return nil if poll.nil?

    {
      options: Array(poll[:choices]),
      expires_in: poll[:expiredAfter].presence,
      multiple: ActiveModel::Type::Boolean.new.cast(poll[:multiple]),
    }.compact
  end

  def post_poll_options
    options = poll_options
    return if options.nil?

    poll = poll_param
    expired_after = millis_param(poll[:expiredAfter], '#/properties/poll/properties/expiredAfter')
    expires_at = millis_time_param(poll[:expiresAt], '#/properties/poll/properties/expiresAt')
    options[:expires_in] = if expired_after
                             expired_after / 1000.0
                           elsif expires_at
                             (expires_at - Time.current).ceil
                           end
    options.compact
  end

  def reaction_exists?(reaction)
    name, domain = reaction.to_s.split('@')
    custom_emoji = CustomEmoji.find_by(shortcode: name, domain: domain)
    @note.status_reactions.exists?(account: current_account, name: name, custom_emoji: custom_emoji)
  end

  def mastodon_visibility(visibility)
    { 'public' => 'public', 'home' => 'unlisted', 'followers' => 'private', 'specified' => 'direct' }.fetch(visibility.to_s, 'public')
  end

  def reply_visibility(reply)
    visibility = mastodon_visibility(params[:visibility])
    return visibility if reply.nil?

    raise CannotReplyToSpecifiedVisibilityNoteError if (reply.direct_visibility? || reply.limited_visibility?) && visibility != 'direct'

    return 'private' if reply.private_visibility? && %w(public unlisted).include?(visibility)
    return 'unlisted' if reply.unlisted_visibility? && visibility == 'public'

    visibility
  end

  def status_text
    text = params[:text].to_s
    return text unless mastodon_visibility(params[:visibility]) == 'direct'

    prefix = specified_mention_prefix(text)
    prefix.present? ? "#{prefix} #{text}".strip : text
  end

  def specified_mention_prefix(text)
    ids = Array(params[:visibleUserIds]).first(100).map(&:to_s).compact_blank
    return '' if ids.empty?

    Account.where(id: ids).filter_map do |account|
      token = "@#{account.acct}"
      token unless text.match?(/#{Regexp.escape(token)}(?![\w@.-])/i)
    end.join(' ')
  end

  def reject_compound_id_params!
    key = SCALAR_ID_PARAMS.find { |name| params[name].is_a?(Array) || params[name].is_a?(ActionController::Parameters) }
    render_invalid_param("#/properties/#{key}", 'must be string') if key
  end

  def set_note
    @note = Status.find(params[:noteId])
    authorize @note, :show?
  rescue ActiveRecord::RecordNotFound, Mastodon::NotPermittedError
    render_error('No such note', 'NO_SUCH_NOTE', 404)
  end

  def require_note_page_access!
    require_misskey_local_content_access!(!@note.local? || local_status_page_accessible?, 'Status')
  end

  def public_feed(**options)
    PublicFeed.new(current_account, { with_replies: true, with_reblogs: true }.merge(options))
  end

  def tag_feed_options
    {
      only_media: ActiveModel::Type::Boolean.new.cast(params[:withFiles]),
      local: params[:host].to_s == '.',
    }
  end

  def serialize(status)
    MisskeyCompat::NoteSerializer.serialize(status, current_account: current_account)
  end

  def serialize_scheduled(scheduled_status)
    params_hash = scheduled_status.params || {}

    {
      id: MisskeyCompat::MiId.encode(scheduled_status.id),
      updatedAt: scheduled_status.scheduled_at&.iso8601,
      scheduledAt: scheduled_status.scheduled_at&.iso8601,
      reason: nil,
      channel: nil,
      renote: nil,
      reply: nil,
      data: {
        text: params_hash['text'],
        useCw: params_hash['spoiler_text'].present?,
        cw: params_hash['spoiler_text'].presence,
        visibility: MisskeyCompat::NoteSerializer::VISIBILITY_MAP.fetch(params_hash['visibility'], 'public'),
        localOnly: ActiveModel::Type::Boolean.new.cast(params_hash['local_only']) || false,
        reactionAcceptance: params_hash['reaction_acceptance'],
        files: scheduled_status.media_attachments.map { |media| MisskeyCompat::DriveFileSerializer.serialize(media) },
        poll: nil,
        visibleUserIds: [],
      },
    }
  end

  def serialize_draft(draft, statuses_by_id: nil, context: nil)
    MisskeyCompat::StatusDraftSerializer.serialize(draft, current_account: current_account, statuses_by_id: statuses_by_id, context: context)
  end

  def draft_reference_statuses(drafts)
    ids = drafts.flat_map { |draft| [draft.data['in_reply_to_id'], draft.data['quoted_status_id']] }.compact.uniq
    statuses = Status.where(id: ids).to_a
    statuses.index_by(&:id)
  end

  def validate_draft_params!
    raise ArgumentError, 'scheduled drafts are not supported' if ActiveModel::Type::Boolean.new.cast(params[:isActuallyScheduled])
    raise ArgumentError, 'text is too long' if params[:text].to_s.length > StatusLengthValidator.max_chars
    raise ArgumentError, 'cw is too long' if params[:cw].to_s.length > 100
    raise ArgumentError, 'too many files' if Array(params[:fileIds]).length > Status.local_media_attachments_limit

    reaction_acceptance_option if params.key?(:reactionAcceptance)

    poll = poll_param
    return if poll.nil?

    choices = Array(poll[:choices])
    raise ArgumentError, 'invalid poll choices' if choices.length > PollOptionsValidator::MAX_OPTIONS || choices.any? { |choice| choice.blank? || choice.to_s.each_grapheme_cluster.count > PollOptionsValidator::MAX_OPTION_CHARS }
  end

  def draft_references_valid?
    {
      replyId: ['No such reply target', 'NO_SUCH_REPLY_TARGET'],
      renoteId: ['No such renote target', 'NO_SUCH_RENOTE_TARGET'],
    }.each do |key, (message, code)|
      next if params[key].blank?

      status = Status.find_by(id: params[key])
      next if status && StatusPolicy.new(current_account, status).show?

      render_error(message, code, 404)
      return false
    end

    true
  end

  def misskey_draft_data(existing: nil)
    data = existing&.deep_dup || {
      'status' => nil,
      'spoiler_text' => nil,
      'content_type' => composed_content_type,
      'local_only' => false,
      'sensitive' => false,
      'visibility' => 'public',
      'visible_user_ids' => [],
    }

    data['status'] = params[:text] if params.key?(:text)
    data['spoiler_text'] = params[:cw] if params.key?(:cw)
    data['content_type'] = composed_content_type if params.key?(:text)
    data['local_only'] = ActiveModel::Type::Boolean.new.cast(params[:localOnly]) if params.key?(:localOnly)
    data['in_reply_to_id'] = params[:replyId].presence if params.key?(:replyId)
    data['visibility'] = mastodon_visibility(params[:visibility]) if params.key?(:visibility)
    data['visible_user_ids'] = Array(params[:visibleUserIds]).first(100) if params.key?(:visibleUserIds)
    data['poll'] = poll_options if params.key?(:poll)
    data['quoted_status_id'] = params[:renoteId].presence if params.key?(:renoteId)
    data['reaction_acceptance'] = params[:reactionAcceptance] if params.key?(:reactionAcceptance)
    data['scheduled_at'] = params[:scheduledAt].present? ? scheduled_at_option.iso8601 : nil if params.key?(:scheduledAt)
    data.compact
  end

  def save_draft_with_media!(draft, media_ids)
    ids = Array(media_ids).map(&:to_i)

    current_account.with_lock do
      draft.save!
      media = current_account.media_attachments.where(status_id: nil, scheduled_status_id: nil).outside_chat
        .where(status_draft_id: [nil, draft.id]).where(id: ids).index_by(&:id)
      raise MisskeyCompat::DriveFileResolver::NoSuchFileError unless ids.all? { |id| media.key?(id) }

      draft.media_attachments.where.not(id: ids).update_all(status_draft_id: nil)
      ids.each { |id| media.fetch(id).update!(status_draft: draft) }
    end
  end

  def render_draft_validation_error(error)
    code = error.record.errors.include?(:data) ? 'DRAFT_TOO_LARGE' : 'TOO_MANY_DRAFTS'
    render_error(error.record.errors.full_messages.first, code, 400)
  end

  def enforce_status_draft_rate_limit!
    rate_limited?(:status_drafts)
  end

  def enforce_reaction_rate_limit!
    enforce_account_rate_limit!(:status_reactions)
  rescue Mastodon::RateLimitExceededError
    render_error(I18n.t('errors.429'), 'RATE_LIMIT_EXCEEDED', 429)
  end

  def serialize_collection(statuses)
    context = MisskeyCompat::SerializationContext.for(statuses, current_account: current_account)
    statuses.map { |status| MisskeyCompat::NoteSerializer.serialize(status, context: context) }
  end

  def render_notes(statuses)
    statuses = statuses.to_a
    render json: serialize_collection(statuses)
  end

  def until_id
    params[:untilId].presence
  end

  def since_id
    params[:sinceId].presence
  end

  def timeline_pagination_limit
    pagination_limit(default: 10, max: 100)
  end

  def timeline_with_files?
    ActiveModel::Type::Boolean.new.cast(params[:withFiles])
  end

  def timeline_with_renotes?
    !params.key?(:withRenotes) || ActiveModel::Type::Boolean.new.cast(params[:withRenotes])
  end

  def timeline_with_replies?
    ActiveModel::Type::Boolean.new.cast(params[:withReplies])
  end

  def invalid_timeline_file_replies?(kind)
    return false unless timeline_with_files? && timeline_with_replies?

    id = kind == :local ? 'dd9c8400-1cb5-4eef-8a31-200c5f933793' : 'dfaa3eb7-8002-4cb7-bcc4-1095df46656f'
    render_error('Specifying both withReplies and withFiles is not supported', 'BOTH_WITH_REPLIES_AND_WITH_FILES', 400, id: id)
    true
  end

  def hybrid_timeline_available?
    return false if RoleplayModeHelper.roleplay_public_timelines_hidden_from_admins? || RoleplayModeHelper.roleplay_local_timeline_disabled?

    case Setting.local_live_feed_access
    when 'public', 'authenticated'
      true
    when 'disabled'
      current_user.can?(:view_feeds)
    else
      false
    end
  end

  def global_note_filters_match?(status)
    {
      reply: -> { status.in_reply_to_id.present? },
      renote: -> { status.reblog? || status.quote&.accepted? || false },
      withFiles: -> { status.ordered_media_attachments.any? },
      poll: -> { status.poll_id.present? },
    }.all? { |key, matches| params[key].nil? || ActiveModel::Type::Boolean.new.cast(params[key]) == matches.call }
  end

  def filtered_timeline(feeds, limit, filter_replies: false)
    forward = timeline_min_id.present?
    states = feeds.map { |feed| { feed: feed, buffer: [], cursor: forward ? timeline_min_id : timeline_until_id, scanned: 0, exhausted: false } }
    seen = Set.new
    results = []

    while results.size < limit
      states.each { |state| fill_timeline_buffer(state, forward, limit) if state[:buffer].empty? && !state[:exhausted] }
      available = states.reject { |state| state[:buffer].empty? }
      break if available.empty?

      state = available.public_send(forward ? :min_by : :max_by) { |item| item[:buffer].first.id }
      status = state[:buffer].shift
      next unless seen.add?(status.id)
      next if timeline_with_files? && status.ordered_media_attachments.empty?
      next if !timeline_with_renotes? && pure_timeline_renote?(status)
      next if filter_replies && !timeline_with_replies? && status.in_reply_to_account_id.present? && status.in_reply_to_account_id != status.account_id
      next if block_given? && !yield(status)

      results << status
    end

    results
  end

  def fill_timeline_buffer(state, forward, limit)
    while state[:buffer].empty? && state[:scanned] < TIMELINE_SCAN_LIMIT
      max_id = forward ? timeline_until_id : state[:cursor]
      min_id = forward ? state[:cursor] : nil
      batch_size = [[limit * 2, TIMELINE_MIN_BATCH_SIZE].max, TIMELINE_BATCH_SIZE, TIMELINE_SCAN_LIMIT - state[:scanned]].min
      page = state[:feed].get(batch_size, max_id, timeline_since_id, min_id).to_a
      state[:scanned] += batch_size

      if page.any?
        ActiveRecord::Associations::Preloader.new(records: page, associations: :media_attachments).call if timeline_with_files? || !timeline_with_renotes?
        state[:buffer] = page.sort_by(&:id)
        state[:buffer].reverse! unless forward
        pagination_max_id = state[:feed].pagination_max_id if state[:feed].respond_to?(:pagination_max_id)
        state[:cursor] = forward ? page.max_by(&:id).id : (pagination_max_id || page.min_by(&:id).id)
      elsif !forward && state[:feed].respond_to?(:pagination_max_id) && state[:feed].pagination_max_id && state[:feed].pagination_max_id != state[:cursor]
        state[:cursor] = state[:feed].pagination_max_id
      else
        state[:exhausted] = true
      end
    end

    state[:exhausted] = true if state[:scanned] >= TIMELINE_SCAN_LIMIT && state[:buffer].empty?
  end

  def pure_timeline_renote?(status)
    status.reblog? && status.text.blank? && status.spoiler_text.blank? && status.ordered_media_attachments.empty?
  end

  def timeline_until_id
    until_id || snowflake_id_at(params[:untilDate])
  end

  def timeline_since_id
    timeline_until_id.present? ? timeline_since_boundary : nil
  end

  def timeline_min_id
    timeline_until_id.blank? ? timeline_since_boundary : nil
  end

  def timeline_since_boundary
    since_id || snowflake_id_at(params[:sinceDate])
  end

  def snowflake_id_at(value)
    Mastodon::Snowflake.id_at(compat_time(value), with_random: false) if value.present?
  end

  def normalize_reaction(reaction)
    reaction = reaction[1..-2] if reaction.start_with?(':') && reaction.end_with?(':')
    reaction.delete_suffix('@.')
  end

  def reaction_key(reaction)
    custom = reaction.custom_emoji
    return reaction.name if custom.nil?

    custom.domain.present? ? "#{reaction.name}@#{custom.domain}" : reaction.name
  end
end
