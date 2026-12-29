# frozen_string_literal: true

class Api::MisskeyCompat::MutesController < Api::MisskeyCompat::BaseController
  prohibits_moved_accounts :create, :renote_create
  requires_write_scope :create, :destroy, :renote_create, :renote_destroy
  requires_misskey_permission 'read:mutes', :index, :renote_list
  requires_misskey_permission 'write:mutes', :create, :destroy, :renote_create, :renote_destroy

  before_action :require_user!
  before_action :set_target!, except: [:index, :renote_list]

  def index
    mutes = current_account.mute_relationships.includes(:target_account).order(id: :desc)
    mutes = mutes.where(id: ...params[:untilId].to_i) if params[:untilId].present?
    mutes = mutes.where('mutes.id > ?', params[:sinceId].to_i) if params[:sinceId].present?
    mutes = mutes.limit(pagination_limit(default: 30, max: 100)).to_a
    collection = MisskeyCompat::UserCollectionContext.for(mutes.map(&:target_account), viewer: current_account)

    render json: mutes.map { |mute| serialize_muting(mute, collection) }
  end

  def create
    expires_at = params[:expiresAt]
    return render_invalid_param('#/expiresAt', 'must be an integer or null') unless expires_at.nil? || expires_at.is_a?(Integer)

    duration = 0
    unless expires_at.nil? || expires_at.zero?
      duration_ms = expires_at - (Time.now.utc.to_f * 1000).floor
      return head 204 if duration_ms <= 0

      duration = (duration_ms + 999) / 1000
    end

    MuteService.new.call(current_account, @target, notifications: ActiveModel::Type::Boolean.new.cast(params.fetch(:notifications, true)), duration: duration)
    head 204
  end

  def destroy
    UnmuteService.new.call(current_account, @target)
    head 204
  end

  def renote_list
    follows = current_account.active_relationships.includes(:target_account).where(show_reblogs: false).order(id: :desc)
    follows = follows.where(id: ...params[:untilId].to_i) if params[:untilId].present?
    follows = follows.where('follows.id > ?', params[:sinceId].to_i) if params[:sinceId].present?
    follows = follows.limit(pagination_limit(default: 30, max: 100)).to_a
    collection = MisskeyCompat::UserCollectionContext.for(follows.map(&:target_account), viewer: current_account)

    render json: follows.map { |follow| serialize_renote_muting(follow, collection) }
  end

  def renote_create
    follow = current_account.active_relationships.find_by(target_account: @target)
    follow&.update!(show_reblogs: false)
    head 204
  end

  def renote_destroy
    follow = current_account.active_relationships.find_by(target_account: @target)
    follow&.update!(show_reblogs: true)
    head 204
  end

  private

  def serialize_muting(mute, collection)
    {
      id: MisskeyCompat::MiId.encode(mute.id),
      createdAt: mute.created_at.iso8601,
      expiresAt: mute.expires_at&.utc&.iso8601(3),
      muteeId: MisskeyCompat::MiId.encode(mute.target_account_id),
      mutee: MisskeyCompat::UserSerializer.serialize(mute.target_account, detailed: true, viewer: current_account, relationships: collection.relationships, collection:),
    }
  end

  def serialize_renote_muting(follow, collection)
    {
      id: MisskeyCompat::MiId.encode(follow.id),
      createdAt: follow.created_at.iso8601,
      muteeId: MisskeyCompat::MiId.encode(follow.target_account_id),
      mutee: MisskeyCompat::UserSerializer.serialize(follow.target_account, detailed: true, viewer: current_account, relationships: collection.relationships, collection:),
    }
  end

  def set_target!
    @target = Account.without_requested_deletion.find(params[:userId])
  rescue ActiveRecord::RecordNotFound
    render_error('No such user', 'NO_SUCH_USER', 404)
  end
end
