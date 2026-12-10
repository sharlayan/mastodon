# frozen_string_literal: true

class Scheduler::MuteExpirationScheduler
  include Sidekiq::Worker

  sidekiq_options retry: 0, lock: :until_executed, lock_ttl: 1.hour.to_i

  def perform
    Mute.expired.includes(:account, :target_account).find_each do |mute|
      UnmuteService.new.call(mute.account, mute.target_account)
    end
  end
end
