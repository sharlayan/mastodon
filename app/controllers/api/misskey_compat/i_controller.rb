# frozen_string_literal: true

class Api::MisskeyCompat::IController < Api::MisskeyCompat::BaseController
  MAX_MUTED_WORDS_BYTES = 64.kilobytes
  MAX_MUTED_INSTANCES = 100
  MAX_MUTED_EMOJIS = 1_000
  FOLLOW_APPROVAL_SETTINGS = {
    followApprovalLocalSeconds: :follow_approval_local_seconds,
    followApprovalRemoteSeconds: :follow_approval_remote_seconds,
  }.freeze

  PROFILE_IMAGE_ERRORS = {
    avatarId: {
      missing: ['No such avatar file', 'NO_SUCH_AVATAR', '539f3a45-f215-4f81-a9a8-31293640207f'],
      not_image: ['The file specified as an avatar is not an image', 'AVATAR_NOT_AN_IMAGE', 'f419f9f8-2f4d-46b1-9fb4-49d3a2fd7191'],
      sensitive: ['The file specified as an avatar is marked as sensitive.', 'AVATAR_IS_SENSITIVE', '71bb5e53-4742-4609-b465-36081e131208'], # rubocop:disable I18n/RailsI18n/DecorateString
    },
    bannerId: {
      missing: ['No such banner file', 'NO_SUCH_BANNER', '0d8f5629-f210-41c2-9433-735831a58595'],
      not_image: ['The file specified as a banner is not an image', 'BANNER_NOT_AN_IMAGE', '75aedb19-2afd-4e6d-87fc-67941256fa60'],
      sensitive: ['The file specified as a banner is marked as sensitive.', 'BANNER_IS_SENSITIVE', 'e148b34c-9f33-4300-93e0-7817008fb366'], # rubocop:disable I18n/RailsI18n/DecorateString
    },
  }.freeze

  SCALAR_ID_PARAMS = %i(noteId announcementId).freeze

  class ProfileImageError < StandardError
    attr_reader :key, :reason

    def initialize(key, reason)
      @key = key
      @reason = reason
      super("#{key} #{reason}")
    end
  end

  class InvalidParamError < StandardError
    attr_reader :param, :reason

    def initialize(param, reason)
      @param = param
      @reason = reason
      super("#{param} #{reason}")
    end
  end

  rescue_from ProfileImageError do |e|
    message, code, id = PROFILE_IMAGE_ERRORS.fetch(e.key).fetch(e.reason)
    render_error(message, code, 400, id: id)
  end

  rescue_from InvalidParamError do |e|
    render_invalid_param(e.param, e.reason)
  end

  include Api::MisskeyCompat::CredentialConfirmation

  UPDATE_EMAIL_INCORRECT_PASSWORD_ID = 'e54c1d7e-e7d6-4103-86b6-0a95069b4ad3'
  EMAIL_UNAVAILABLE_ID = 'a2defefb-f220-8849-0af6-17f816099323'
  EMAIL_REQUIRED_ID = '324c7a88-59f2-492f-903f-89134f93e47e'

  prohibits_moved_accounts :pin
  requires_write_scope :update, :read_announcement, :pin, :unpin, :change_password, :update_email
  requires_misskey_permission 'read:account', :show
  requires_misskey_permission 'write:account', :update, :read_announcement, :pin, :unpin, :change_password, :update_email

  before_action :require_user!
  before_action :require_native_user_token!, only: [:change_password, :update_email]
  before_action :reject_compound_id_params!

  def show
    render json: me_json
  end

  def update
    return unless object_body!
    return render_invalid_param('#/properties/chatScope', 'must be a chat policy') if params.key?(:chatScope) && %w(everyone followers following mutual none).exclude?(params[:chatScope])

    approval_settings = follow_approval_settings

    current_user.transaction do
      approval_settings.each { |key, value| current_user.settings[key] = value }
      current_user.save! if approval_settings.present?
      apply_profile!
      apply_privacy!
      apply_muted_words!
      apply_muted_instances!
      apply_muted_emojis!
    end

    render json: me_json
  end

  def change_password
    return unless object_body! && require_string_params!(:currentPassword, :newPassword, optional: [:token])
    return render_invalid_param('#/properties/newPassword/minLength', 'must NOT have fewer than 1 characters') if params[:newPassword].empty?
    return unless confirm_credentials!(params[:currentPassword])

    current_user.update!(password: params[:newPassword], password_confirmation: params[:newPassword])
    current_user.session_activations.destroy_all

    head 204
  end

  def update_email
    return unless object_body! && require_string_params!(:password, optional: [:email, :token])
    return if rate_limited?(:misskey_compat_email_request)
    return unless confirm_credentials!(params[:password], incorrect_password_id: UPDATE_EMAIL_INCORRECT_PASSWORD_ID)
    return render_error('Email address is required.', 'EMAIL_REQUIRED', 400, id: EMAIL_REQUIRED_ID) if params[:email].nil? # rubocop:disable I18n/RailsI18n/DecorateString

    current_user.email = params[:email].strip
    return render_error('Unavailable email address.', 'UNAVAILABLE', 400, id: EMAIL_UNAVAILABLE_ID) unless current_user.save # rubocop:disable I18n/RailsI18n/DecorateString

    render json: me_json
  end

  def read_announcement
    announcement = BoardAnnouncement.published.find_by(id: params[:announcementId])
    return render_error('No such announcement', 'NO_SUCH_ANNOUNCEMENT', 404) if announcement.nil?

    BoardAnnouncementRead.find_or_create_by(account: current_account, board_announcement: announcement)
    head 204
  end

  def pin
    status = pinnable_status
    return if performed?

    StatusPin.create!(account: current_account, status: status)
    distribute_pin_activity!(status, ActivityPub::AddNoteSerializer)
    render json: me_json
  rescue ActiveRecord::RecordInvalid
    render_error('You can not pin this note', 'CANNOT_PIN', 400)
  end

  def unpin
    status = pinnable_status
    return if performed?

    pin = StatusPin.find_by(account: current_account, status: status)
    if pin
      pin.destroy!
      distribute_pin_activity!(status, ActivityPub::RemoveNoteSerializer)
    end
    render json: me_json
  end

  private

  def follow_approval_settings
    FOLLOW_APPROVAL_SETTINGS.each_with_object({}) do |(key, setting), settings|
      next unless params.key?(key)

      value = params[key]
      raise InvalidParamError.new("#/properties/#{key}", 'must be null or an integer between 0 and 2592000') unless value.nil? || (value.is_a?(Integer) && value.between?(0, 30.days.to_i))

      settings[setting] = value
    end
  end

  def pinnable_status
    status = Status.find_by(id: params[:noteId])
    render_error('No such note', 'NO_SUCH_NOTE', 404) and return if status.nil? || status.account_id != current_account.id

    status
  end

  def distribute_pin_activity!(status, serializer)
    json = ActiveModelSerializers::SerializableResource.new(status, serializer: serializer, adapter: ActivityPub::Adapter).as_json
    ActivityPub::RawDistributionWorker.perform_async(json.to_json, current_account.id)
  end

  def me_json
    data = MisskeyCompat::UserSerializer.serialize(current_account, detailed: true, me_user: current_user)
    data[:hasUnreadAnnouncement] = unread_announcement?
    data[:policies] = compat_policies
    data.merge!(MisskeyCompat::UserSerializer.secret_fields(current_user)) if native_user_token?
    data
  end

  def birthday_param
    value = params[:birthday]
    return if value.nil?
    raise InvalidParamError.new('#/properties/birthday', 'must match YYYY-MM-DD') unless value.is_a?(String) && value.match?(/\A\d{4}-\d{2}-\d{2}\z/)

    value
  end

  def apply_profile!
    attrs = {}
    attrs[:display_name] = params[:name].to_s if params.key?(:name)
    attrs[:note] = params[:description].to_s if params.key?(:description)
    attrs[:followed_message] = params[:followedMessage].to_s.presence if params.key?(:followedMessage)
    attrs[:location] = params[:location].to_s.presence if params.key?(:location)
    attrs[:birthday] = birthday_param if params.key?(:birthday)
    attrs[:is_cat] = boolean_param(params[:isCat]) if params.key?(:isCat)
    attrs[:locked] = boolean_param(params[:isLocked]) if params.key?(:isLocked)
    attrs[:discoverable] = boolean_param(params[:isExplorable]) if params.key?(:isExplorable)
    attrs[:actor_type] = boolean_param(params[:isBot]) ? 'Service' : 'Person' if params.key?(:isBot)
    attrs[:fields_attributes] = fields_attributes if params.key?(:fields)
    attrs[:avatar_decorations] = avatar_decorations_attributes if params.key?(:avatarDecorations)

    hide = ff_hide_collections
    attrs[:hide_collections] = hide unless hide.nil?

    attrs.merge!(profile_image_attributes(:avatar, :avatarId))
    attrs.merge!(profile_image_attributes(:header, :bannerId))

    UpdateAccountService.new.call(current_account, attrs, raise_error: true) if attrs.present?
  end

  def apply_privacy!
    settings = {}
    settings['noindex'] = boolean_param(params[:noCrawle]) if params.key?(:noCrawle)
    settings['default_sensitive'] = boolean_param(params[:alwaysMarkNsfw]) if params.key?(:alwaysMarkNsfw)
    settings['auto_accept_followed'] = boolean_param(params[:autoAcceptFollowed]) if params.key?(:autoAcceptFollowed)
    settings['show_reactions'] = boolean_param(params[:publicReactions]) if params.key?(:publicReactions)
    settings['show_online_status'] = !boolean_param(params[:hideOnlineStatus]) if params.key?(:hideOnlineStatus)
    settings['prevent_ai_learning'] = boolean_param(params[:preventAiLearning]) if params.key?(:preventAiLearning)
    settings['default_language'] = params[:lang].to_s.presence if params.key?(:lang)
    settings['chat_policy'] = params[:chatScope] if params.key?(:chatScope)

    previous_chat_policy = current_user.settings[:chat_policy]
    current_user.update!(settings_attributes: settings) if settings.present?
    if current_user.settings[:chat_policy] != previous_chat_policy
      ActiveRecord.after_all_transactions_commit do
        ActivityPub::UpdateDistributionWorker.perform_in(ActivityPub::UpdateDistributionWorker::DEBOUNCE_DELAY, current_account.id)
      end
    end
  end

  def fields_attributes
    fields = object_items(params[:fields], '#/properties/fields')
    fields.first(Account.fields_limit).map do |field|
      { name: field[:name].to_s, value: field[:value].to_s }
    end
  end

  def avatar_decorations_attributes
    object_items(params[:avatarDecorations], '#/properties/avatarDecorations').map do |config|
      {
        id: MisskeyCompat::MiId.decode(config[:id]),
        angle: config[:angle],
        flip_h: config[:flipH],
        offset_x: config[:offsetX],
        offset_y: config[:offsetY],
        scale: config.key?(:scale) ? config[:scale] : 1.0,
        opacity: config.key?(:opacity) ? config[:opacity] : 1.0,
      }
    end
  end

  def object_items(value, param)
    items = Array(value)
    raise InvalidParamError.new(param, 'must be array of objects') unless items.all?(ActionController::Parameters)

    items
  end

  def reject_compound_id_params!
    key = SCALAR_ID_PARAMS.find { |name| params[name].is_a?(Array) || params[name].is_a?(ActionController::Parameters) }
    render_invalid_param("#/properties/#{key}", 'must be string') if key
  end

  def ff_hide_collections
    visibility = params[:followingVisibility] || params[:followersVisibility] || params[:ffVisibility]
    return nil if visibility.nil?

    visibility.to_s != 'public'
  end

  def profile_image_attributes(attachment, key)
    return {} unless params.key?(key)

    id = params[key]
    return { attachment => nil } if id.nil?
    raise InvalidParamError.new("#/properties/#{key}", 'must be string') unless id.is_a?(String)
    return {} if id.blank?

    drive_file = current_account.drive_files.find_by(id: id) if Setting.drive_enabled && current_account.local?
    if drive_file
      raise ProfileImageError.new(key, :not_image) unless Account::Avatar::AVATAR_IMAGE_MIME_TYPES.include?(drive_file.file_content_type)
      raise ProfileImageError.new(key, :sensitive) if drive_file.sensitive?

      return { "#{attachment}_drive_file_id": drive_file.id }
    end

    media = current_account.media_attachments.find_by(id: id)
    raise ProfileImageError.new(key, :missing) if media.nil?
    raise ProfileImageError.new(key, :not_image) unless media.image?
    raise ProfileImageError.new(key, :sensitive) if media.drive_pointer? ? media.drive_file.sensitive? : media.status&.sensitive?

    { attachment => media.file }
  end

  def boolean_param(value)
    ActiveModel::Type::Boolean.new.cast(value)
  end

  def apply_muted_words!
    apply_muted_word_setting!('misskey_muted_words', params[:mutedWords])
    apply_muted_word_setting!('misskey_hard_muted_words', params[:hardMutedWords])
  end

  def apply_muted_word_setting!(key, value)
    return if value.nil?

    raise ArgumentError, "#{key} must be an array" unless value.is_a?(Array)

    encoded = JSON.generate(value)
    raise ArgumentError, "#{key} is too large" if encoded.bytesize > MAX_MUTED_WORDS_BYTES

    current_user.update!(settings_attributes: { key => encoded })
  end

  def apply_muted_instances!
    return if params[:mutedInstances].nil?

    raise ArgumentError, 'mutedInstances must be an array' unless params[:mutedInstances].is_a?(Array)
    raise ArgumentError, 'mutedInstances has too many items' if params[:mutedInstances].size > MAX_MUTED_INSTANCES

    desired = params[:mutedInstances].filter_map { |host| host.to_s.downcase.strip.presence }.uniq
    existing = current_account.domain_mutes.pluck(:domain)

    (existing - desired).each { |domain| current_account.unmute_domain!(domain) }
    (desired - existing).each do |domain|
      current_account.mute_domain!(domain)
    rescue ActiveRecord::RecordInvalid
      next
    end
  end

  def apply_muted_emojis!
    return if params[:mutedEmojis].nil?

    raise ArgumentError, 'mutedEmojis must be an array' unless params[:mutedEmojis].is_a?(Array)
    raise ArgumentError, 'mutedEmojis has too many items' if params[:mutedEmojis].size > MAX_MUTED_EMOJIS

    MisskeyCompat::MutedEmojiConverter.apply(current_account, params[:mutedEmojis])
  end

  def unread_announcement?
    BoardAnnouncement.published
      .for_account(current_account)
      .where(silence: false)
      .where.not(id: BoardAnnouncementRead.where(account: current_account).select(:board_announcement_id))
      .exists?
  end
end
