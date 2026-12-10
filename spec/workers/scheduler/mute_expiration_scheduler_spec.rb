# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scheduler::MuteExpirationScheduler do
  let(:account) { Fabricate(:account) }

  it 'removes expired mutes whose expiry job never deleted them and keeps the others' do
    expired = Fabricate(:mute, account: account, expires_at: 1.minute.ago)
    pending = Fabricate(:mute, account: account, expires_at: 1.day.from_now)
    permanent = Fabricate(:mute, account: account)

    described_class.new.perform

    expect(Mute.exists?(expired.id)).to be false
    expect(account.reload.muting?(expired.target_account)).to be false
    expect(Mute.where(id: [pending.id, permanent.id]).count).to eq 2
  end

  it 'lets an early expiry job reschedule itself so the mute still expires' do
    mute = Fabricate(:mute, account: account, expires_at: 1.hour.from_now)

    DeleteMuteWorker.new.perform(mute.id)

    expect(Mute.exists?(mute.id)).to be true
    expect(DeleteMuteWorker).to have_enqueued_sidekiq_job(mute.id).at(mute.expires_at)
  end
end
