# frozen_string_literal: true

# == Schema Information
#
# Table name: account_media_sensitizations
#
#  id                :bigint(8)        not null, primary key
#  created_at        :datetime         not null
#  updated_at        :datetime         not null
#  account_id        :bigint(8)        not null
#  target_account_id :bigint(8)        not null
#
class AccountMediaSensitization < ApplicationRecord
  include Paginable

  CACHE_KEY_PREFIX = 'media_sensitized_account_ids'
  SYSTEM_EVENT = 'media_sensitizations_changed'

  belongs_to :account
  belongs_to :target_account, class_name: 'Account'

  validates :account_id, uniqueness: { scope: :target_account_id }
  validate :target_is_not_self

  after_commit :invalidate_cache

  class << self
    def target_account_ids_for(account_id)
      return Set.new if account_id.blank?

      Rails.cache.fetch(cache_key_for(account_id), expires_in: 1.day) do
        where(account_id: account_id).pluck(:target_account_id).to_set
      end
    end

    def cache_key_for(account_id)
      [CACHE_KEY_PREFIX, account_id]
    end

    def invalidate_cache_for(account_id)
      Rails.cache.delete(cache_key_for(account_id))
      RedisConnection.with { |redis| redis.publish("timeline:system:#{account_id}", { event: SYSTEM_EVENT }.to_json) }
    end
  end

  private

  def target_is_not_self
    errors.add(:target_account_id, :invalid) if account_id.present? && account_id == target_account_id
  end

  def invalidate_cache
    self.class.invalidate_cache_for(account_id)
  end
end
