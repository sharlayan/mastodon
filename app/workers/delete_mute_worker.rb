# frozen_string_literal: true

class DeleteMuteWorker
  include Sidekiq::Worker

  def perform(mute_id)
    mute = Mute.find_by(id: mute_id)
    return if mute.nil? || !mute.expires?

    if mute.expired?
      UnmuteService.new.call(mute.account, mute.target_account)
    else
      self.class.perform_at(mute.expires_at, mute.id)
    end
  end
end
