# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Media sensitizations' do
  include_context 'with API authentication', oauth_scopes: 'read:mutes write:mutes read:statuses read:follows'

  let(:target) { Fabricate(:account) }
  let!(:target_status) { Fabricate(:status, account: target, sensitive: false) }

  describe 'POST /api/v1/accounts/:account_id/media_sensitization' do
    subject { post "/api/v1/accounts/#{target.id}/media_sensitization", headers: headers }

    it_behaves_like 'forbidden for wrong scope', 'read:mutes'

    it 'marks the relationship and forces sensitive on the target statuses for this viewer only', :aggregate_failures do
      other_user = Fabricate(:user)
      other_token = Fabricate(:accessible_access_token, resource_owner_id: other_user.id, scopes: 'read:statuses')

      get "/api/v1/statuses/#{target_status.id}", headers: headers
      expect(response.parsed_body[:sensitive]).to be false

      subject

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:sensitizing_media]).to be true

      get "/api/v1/statuses/#{target_status.id}", headers: headers
      expect(response.parsed_body[:sensitive]).to be true

      get "/api/v1/statuses/#{target_status.id}/history", headers: headers
      expect(response.parsed_body.pluck(:sensitive)).to all(be true)

      get "/api/v1/statuses/#{target_status.id}", headers: { 'Authorization' => "Bearer #{other_token.token}" }
      expect(response.parsed_body[:sensitive]).to be false

      get '/api/v1/accounts/relationships', params: { id: [target.id] }, headers: headers
      expect(response.parsed_body.first[:sensitizing_media]).to be true

      post "/api/v1/accounts/#{target.id}/media_sensitization", headers: headers
      expect(AccountMediaSensitization.where(account: user.account).count).to eq 1
    end

    it 'rejects the own account' do
      post "/api/v1/accounts/#{user.account_id}/media_sensitization", headers: headers

      expect(response).to have_http_status(422)
    end
  end

  describe 'DELETE /api/v1/accounts/:account_id/media_sensitization' do
    before { user.account.sensitize_media!(target) }

    it 'restores the original sensitivity', :aggregate_failures do
      delete "/api/v1/accounts/#{target.id}/media_sensitization", headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body[:sensitizing_media]).to be false

      get "/api/v1/statuses/#{target_status.id}", headers: headers
      expect(response.parsed_body[:sensitive]).to be false
    end
  end

  describe 'GET /api/v1/media_sensitizations' do
    before { user.account.sensitize_media!(target) }

    it_behaves_like 'forbidden for wrong scope', 'write:mutes' do
      subject { get '/api/v1/media_sensitizations', headers: headers }
    end

    it 'returns the targeted accounts' do
      Fabricate(:account_media_sensitization, target_account: target)

      get '/api/v1/media_sensitizations', headers: headers

      expect(response).to have_http_status(200)
      expect(response.parsed_body.pluck(:id)).to eq [target.id.to_s]
    end
  end

  describe 'streamed payloads' do
    before { user.account.sensitize_media!(target) }

    it 'renders per-viewer payloads as sensitive and notifies streaming on change', :aggregate_failures do
      expect(InlineRenderer.render(target_status, user.account, :status)[:sensitive]).to be true
      expect(InlineRenderer.render(target_status, nil, :status)[:sensitive]).to be false

      redis = instance_double(Redis, publish: 1)
      allow(RedisConnection).to receive(:with).and_yield(redis)

      user.account.unsensitize_media!(target)

      expect(redis).to have_received(:publish).with("timeline:system:#{user.account_id}", { event: 'media_sensitizations_changed' }.to_json)
    end
  end
end
