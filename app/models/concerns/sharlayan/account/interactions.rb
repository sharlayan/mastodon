# frozen_string_literal: true

module Sharlayan::Account::Interactions
  extend ActiveSupport::Concern

  FOLLOW_REVIEW_AGE = 1.week.freeze

  included do
    has_many :domain_mutes, class_name: 'AccountDomainMute', dependent: :destroy
    has_many :media_sensitizations, class_name: 'AccountMediaSensitization', inverse_of: :account, dependent: :delete_all
    has_many :media_sensitizations_targeting_account, class_name: 'AccountMediaSensitization', foreign_key: :target_account_id, inverse_of: :target_account, dependent: :delete_all
  end

  def sensitize_media!(other_account)
    @media_sensitized_account_ids = nil
    media_sensitizations.find_or_create_by!(target_account: other_account)
  end

  def unsensitize_media!(other_account)
    @media_sensitized_account_ids = nil
    media_sensitizations.find_by(target_account: other_account)&.destroy
  end

  def sensitizing_media?(other_account)
    media_sensitized_account_ids.include?(other_account.id)
  end

  def media_sensitized_account_ids
    @media_sensitized_account_ids ||= AccountMediaSensitization.target_account_ids_for(id)
  end

  def mute_domain!(other_domain, hide_from_home: nil)
    hide_from_home = false if hide_from_home.nil?

    domain_mute = domain_mutes.create_with(hide_from_home: hide_from_home).find_or_initialize_by(domain: normalized_mute_domain(other_domain))
    domain_mute.save!
    domain_mute.update(hide_from_home: hide_from_home) if domain_mute.hide_from_home? != hide_from_home

    domain_mute
  end

  def normalized_mute_domain(domain)
    normalized_domain(domain)
  rescue Addressable::URI::InvalidURIError
    domain
  end

  def unmute_domain!(other_domain)
    mute = domain_mutes.find_by(domain: normalized_mute_domain(other_domain))
    mute&.destroy
  end

  def auto_accept_follow_from?(other_account)
    local? && !other_account.silenced? && user&.setting_auto_accept_followed && following?(other_account)
  end

  def requires_follow_review?(target_account = nil)
    if target_account&.local?
      key = local? ? :follow_approval_local_seconds : :follow_approval_remote_seconds
      seconds = target_account.user&.settings&.[](key).to_i
      registered_at = local? ? created_at : Mastodon::Snowflake.to_time(id)
      return true if seconds.positive? && registered_at > seconds.seconds.ago
    end

    created = local? ? created_at : remote_actor_published_at
    return false if created.nil? || created <= FOLLOW_REVIEW_AGE.ago || created > Time.current
    return false if remote? && remote_outbox_total_items != 0

    !statuses.exists?
  end

  def reacted?(status, name = nil, custom_emoji = nil)
    if name.nil?
      status.proper.status_reactions.exists?(account: self)
    else
      status.proper.status_reactions.exists?(account: self, name: name, custom_emoji: custom_emoji)
    end
  end
end
