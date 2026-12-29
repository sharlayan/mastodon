# frozen_string_literal: true

class Api::MisskeyCompat::AntennasController < Api::MisskeyCompat::BaseController
  include Api::AntennaFeatureConcern

  prohibits_moved_accounts :create, :remove_note, :update
  requires_write_scope :create, :update, :destroy, :remove_note
  requires_misskey_permission 'read:account', :index, :show, :notes
  requires_misskey_permission 'write:account', :create, :update, :destroy, :remove_note

  include Redisable

  before_action :require_user!
  before_action :set_antenna!, only: [:show, :update, :destroy, :notes, :remove_note]
  before_action :validate_supported_params!, only: [:create, :update]

  def index
    antennas = current_account.antennas.order(id: :desc).to_a
    context = collection_context(antennas)
    render json: antennas.map { |antenna| serialize(antenna, context:) }
  end

  def show
    render json: serialize(@antenna)
  end

  def create
    antenna = current_account.antennas.new(title: antenna_title)
    apply_params!(antenna)
    current_account.with_lock { antenna.save! }
    sync_accounts!(antenna)
    render json: serialize(antenna)
  end

  def update
    @antenna.title = antenna_title if params[:name].present?
    apply_params!(@antenna)
    @antenna.save!
    sync_accounts!(@antenna)
    render json: serialize(@antenna)
  end

  def destroy
    @antenna.destroy!
    head 204
  end

  def notes
    statuses = AntennaFeed.new(@antenna).get(pagination_limit, params[:untilId].presence, params[:sinceId].presence).to_a
    mark_read!(@antenna, statuses.first&.id) if params[:untilId].blank?
    context = MisskeyCompat::SerializationContext.for(statuses, current_account: current_account)
    render json: statuses.map { |status| MisskeyCompat::NoteSerializer.serialize(status, context: context) }
  end

  def remove_note
    status = Status.find_by(id: params[:noteId])
    FeedManager.instance.remove_status_from_antenna(@antenna, status.reblog || status) if status
    head 204
  end

  private

  def set_antenna!
    @antenna = current_account.antennas.find(params[:antennaId])
  rescue ActiveRecord::RecordNotFound
    render_error('No such antenna', 'NO_SUCH_ANTENNA', 404)
  end

  def antenna_title
    params[:name].to_s
  end

  def validate_supported_params!
    return render_invalid_param('#/properties/src', 'unsupported source') if params.key?(:src) && !%w(all users users_blacklist).include?(params[:src])

    return render_invalid_param('#/properties/userListId', 'unsupported user list') if params[:userListId].present?

    %i(caseSensitive localOnly excludeBots excludeNotesInSensitiveChannel).each do |key|
      return render_invalid_param("#/properties/#{key}", 'unsupported option') if truthy(params[key])
    end

    %i(keywords excludeKeywords).each do |key|
      next unless params.key?(key)

      groups = params[key]
      return render_invalid_param("#/properties/#{key}", 'must be an array of string arrays') unless groups.is_a?(Array) && groups.all? { |group| group.is_a?(Array) && group.all?(String) }
      return render_invalid_param("#/properties/#{key}", 'AND keyword groups are unsupported') if groups.any? { |group| group.compact_blank.size > 1 }
    end
  end

  def apply_params!(antenna)
    antenna.keywords = flatten_keywords(params[:keywords]) if params.key?(:keywords)
    antenna.exclude_keywords = flatten_keywords(params[:excludeKeywords]) if params.key?(:excludeKeywords)
    antenna.with_media_only = truthy(params[:withFile]) if params.key?(:withFile)
    antenna.with_replies = truthy(params[:withReplies]) if params.key?(:withReplies)
    antenna.any_keywords = antenna.keywords.empty?

    return unless params.key?(:src)

    case params[:src].to_s
    when 'users'
      antenna.any_accounts = false
      antenna.exclude_accounts = []
    when 'users_blacklist'
      antenna.any_accounts = true
      antenna.exclude_accounts = resolve_account_ids(params[:users]).map(&:to_s)
    else
      antenna.any_accounts = true
      antenna.exclude_accounts = []
    end
  end

  def sync_accounts!(antenna)
    return unless params.key?(:src)

    if params[:src].to_s == 'users'
      ids = resolve_account_ids(params[:users])
      antenna.antenna_accounts.includes_only.where.not(account_id: ids).destroy_all
      ids.each do |account_id|
        antenna.antenna_accounts.create_or_find_by!(account_id: account_id) { |aa| aa.exclude = false }
      end
    else
      antenna.antenna_accounts.includes_only.destroy_all
    end
  end

  def resolve_account_ids(users)
    Array(users).filter_map { |acct| resolve_account(acct)&.id }.uniq
  end

  def resolve_account(acct)
    value = acct.to_s.delete_prefix('@')
    return if value.blank?

    username, domain = value.split('@', 2)
    domain = nil if domain.present? && domain.casecmp?(Rails.configuration.x.local_domain)
    Account.find_remote(username, domain)
  end

  def truthy(value)
    ActiveModel::Type::Boolean.new.cast(value) || false
  end

  def serialize(antenna, context: nil)
    src, users = derive_src_and_users(antenna, context:)

    {
      id: MisskeyCompat::MiId.encode(antenna.id),
      createdAt: antenna.created_at.iso8601,
      name: antenna.title,
      keywords: nest_keywords(antenna.keywords),
      excludeKeywords: nest_keywords(antenna.exclude_keywords),
      src: src,
      userListId: nil,
      users: users,
      caseSensitive: false,
      localOnly: false,
      excludeBots: false,
      withReplies: antenna.with_replies,
      withFile: antenna.with_media_only,
      excludeNotesInSensitiveChannel: false,
      isActive: antenna.available,
      hasUnreadNote: context ? context[:unread][antenna.id] : unread?(antenna),
      notify: false,
    }
  end

  def unread?(antenna)
    latest_note_id(antenna) > last_read_id(antenna)
  end

  def latest_note_id(antenna)
    redis.zrevrange(FeedManager.instance.key(:antenna, antenna.id), 0, 0).first.to_i
  end

  def last_read_id(antenna)
    redis.get(read_key(antenna)).to_i
  end

  def mark_read!(antenna, note_id)
    note_id ||= latest_note_id(antenna)
    return if note_id.to_i.zero?

    redis.set(read_key(antenna), note_id) if note_id.to_i > last_read_id(antenna)
  end

  def read_key(antenna)
    "antenna:#{antenna.id}:read"
  end

  def derive_src_and_users(antenna, context: nil)
    include_ids = context ? context[:include_ids][antenna.id] : antenna.antenna_accounts.includes_only.pluck(:account_id)

    if !antenna.any_accounts? && include_ids.present?
      ['users', accts_for(include_ids, accounts: context&.fetch(:accounts))]
    elsif antenna.exclude_accounts.present?
      ['users_blacklist', accts_for(antenna.exclude_accounts.map(&:to_i), accounts: context&.fetch(:accounts))]
    else
      ['all', []]
    end
  end

  def accts_for(account_ids, accounts: nil)
    if accounts
      ids = account_ids.to_set
      return accounts.values.filter_map { |account| account.acct if ids.include?(account.id) }
    end

    Account.where(id: account_ids).map(&:acct)
  end

  def collection_context(antennas)
    antenna_ids = antennas.map(&:id)
    include_ids = AntennaAccount.includes_only.where(antenna_id: antenna_ids).pluck(:antenna_id, :account_id).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |(antenna_id, account_id), result|
      result[antenna_id] << account_id
    end
    account_ids = include_ids.values.flatten + antennas.flat_map { |antenna| antenna.exclude_accounts.map(&:to_i) }

    {
      include_ids:,
      accounts: Account.where(id: account_ids.uniq).index_by(&:id),
      unread: unread_map(antennas),
    }
  end

  def unread_map(antennas)
    return {} if antennas.empty?

    values = redis.pipelined do |pipeline|
      antennas.each do |antenna|
        pipeline.zrevrange(FeedManager.instance.key(:antenna, antenna.id), 0, 0)
        pipeline.get(read_key(antenna))
      end
    end

    antennas.each_with_index.to_h do |antenna, index|
      [antenna.id, values[index * 2].first.to_i > values[(index * 2) + 1].to_i]
    end
  end

  def flatten_keywords(value)
    Array(value).flatten.map { |keyword| keyword.to_s.strip }.compact_blank.uniq
  end

  def nest_keywords(keywords)
    Array(keywords).flatten.compact_blank.map { |keyword| Array.wrap(keyword) }
  end
end
