# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Misskey-compat charts' do
  let(:user)  { Fabricate(:user) }
  let(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read').token }

  before do
    travel_to(Time.utc(2026, 7, 24, 12, 30))
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    Setting.misskey_compat_enabled = true
  end

  after do
    Setting.misskey_compat_enabled = false
  end

  it 'returns newest-first UTC buckets using the Misskey notes chart shape' do
    account = Fabricate(:account)
    current = Fabricate(:status, account: account, created_at: Time.utc(2026, 7, 24, 12, 10))
    Fabricate(:status, account: account, created_at: Time.utc(2026, 7, 24, 10, 10))
    current.update_columns(deleted_at: Time.utc(2026, 7, 24, 12, 20))

    post '/api/charts/notes', params: { span: 'hour', limit: 3 }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body.dig(:local, :inc)).to eq([1, 0, 1])
    expect(response.parsed_body.dig(:local, :dec)).to eq([1, 0, 0])
    expect(response.parsed_body.dig(:local, :total)).to eq([1, 1, 1])
    expect(response.parsed_body.dig(:remote, :inc)).to eq([0, 0, 0])
  end

  it 'reuses cached finalized and current buckets without regenerating them' do
    first = MisskeyCompat::ChartService.new(name: :users, span: 'hour', limit: 2).call
    second = MisskeyCompat::ChartService.new(name: :users, span: 'hour', limit: 2)
    allow(second).to receive(:generate).and_call_original

    expect(second.call).to eq(first)
    expect(second).to_not have_received(:generate)
  end

  it 'regenerates only the expired newest bucket with the same totals' do
    Fabricate(:status, account: Fabricate(:account))
    first = MisskeyCompat::ChartService.new(name: :notes, span: 'hour', limit: 3).call
    second = MisskeyCompat::ChartService.new(name: :notes, span: 'hour', limit: 3)
    Rails.cache.delete(second.send(:cache_key, second.send(:buckets).first))
    allow(second).to receive(:generate_newest).and_call_original

    expect(second.call).to eq(first)
    expect(second).to have_received(:generate_newest).with(1)
  end

  it 'supports GET and validates the common chart parameters' do
    get '/api/charts/users', params: { span: 'minute', limit: 501 }

    expect(response).to have_http_status(400)
    expect(response.parsed_body.dig(:error, :code)).to eq('INVALID_PARAM')
  end

  it 'advertises all chart endpoints, except Drive charts while Drive is disabled' do
    Setting.drive_enabled = false
    get '/api/endpoints'

    expect(response.parsed_body).to include('charts/notes', 'charts/users', 'charts/user/notes', 'charts/user/pv')
    expect(response.parsed_body).to_not include('charts/drive', 'charts/user/drive')

    post '/api/charts/drive', params: { span: 'day' }, as: :json
    expect(response).to have_http_status(404)
  ensure
    Setting.drive_enabled = false
  end

  it 'returns the stable zero-valued shape without records and sums recorded federation requests across every domain for the server-wide chart' do
    post '/api/charts/ap-request', params: { span: 'day', limit: 2 }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq(
      'deliverFailed' => [0, 0],
      'deliverSucceeded' => [0, 0],
      'inboxReceived' => [0, 0]
    )

    Fabricate(:federation_request_statistic, domain: 'a.example', bucket_at: Time.utc(2026, 7, 24, 12), deliver_succeeded_count: 3, deliver_failed_count: 1, inbox_received_count: 5)
    Fabricate(:federation_request_statistic, domain: 'b.example', bucket_at: Time.utc(2026, 7, 24, 12), deliver_succeeded_count: 4, inbox_received_count: 2)
    Fabricate(:federation_request_statistic, domain: 'a.example', bucket_at: Time.utc(2026, 7, 24, 10), deliver_failed_count: 7)

    post '/api/charts/ap-request', params: { span: 'hour', limit: 3 }, as: :json

    expect(response.parsed_body).to eq(
      'deliverFailed' => [1, 0, 7],
      'deliverSucceeded' => [7, 0, 0],
      'inboxReceived' => [7, 0, 0]
    )
  end

  it 'reports zeroes for recorded federation requests once the admin disables the counter' do
    Fabricate(:federation_request_statistic, domain: 'a.example', bucket_at: Time.utc(2026, 7, 24, 12), deliver_succeeded_count: 3, inbox_received_count: 5)
    Setting.federation_request_statistics_enabled = false

    post '/api/charts/ap-request', params: { span: 'hour', limit: 1 }, as: :json

    expect(response).to have_http_status(200)
    expect(response.parsed_body).to eq(
      'deliverFailed' => [0],
      'deliverSucceeded' => [0],
      'inboxReceived' => [0]
    )
    expect(MisskeyCompat::ChartService.new(name: :ap_request, span: 'hour', limit: 1).call)
      .to eq('deliverFailed' => [0], 'deliverSucceeded' => [0], 'inboxReceived' => [0])

    Setting.federation_request_statistics_enabled = true

    expect(MisskeyCompat::ChartService.new(name: :ap_request, span: 'hour', limit: 1).call)
      .to eq('deliverFailed' => [0], 'deliverSucceeded' => [3], 'inboxReceived' => [5])
  ensure
    Setting.federation_request_statistics_enabled = true
  end

  it 'scopes recorded federation requests to the queried host for the instance chart' do
    Fabricate(:federation_request_statistic, domain: 'a.example', bucket_at: Time.utc(2026, 7, 24, 12), deliver_succeeded_count: 3, deliver_failed_count: 1, inbox_received_count: 5)
    Fabricate(:federation_request_statistic, domain: 'b.example', bucket_at: Time.utc(2026, 7, 24, 12), deliver_succeeded_count: 4)

    post '/api/charts/instance', params: { span: 'hour', limit: 2, host: 'a.example' }, as: :json

    expect(response.parsed_body['requests']).to eq(
      'succeeded' => [3, 0],
      'failed' => [1, 0],
      'received' => [5, 0]
    )
  end

  it 'counts the actual federation domain intersection' do
    local = Fabricate(:account)
    remote = Fabricate(:account, domain: 'remote.example')
    Fabricate(:follow, account: local, target_account: remote)
    Fabricate(:follow, account: remote, target_account: local)

    post '/api/charts/federation', params: { span: 'day', limit: 1 }, as: :json

    expect(response.parsed_body).to include(
      'sub' => [1],
      'pub' => [1],
      'pubsub' => [1]
    )
  end

  it 'generates every supported chart shape' do
    user_id = MisskeyCompat::MiId.encode(user.account.id)
    Setting.drive_enabled = true

    requests = %w(active-users drive federation notes users).index_with { {} }
    requests['instance'] = { host: 'remote.example' }
    %w(drive following notes pv reactions).each { |name| requests["user/#{name}"] = { userId: user_id } }

    requests.each do |path, params|
      post "/api/charts/#{path}", params: params.merge(span: 'day', limit: 1, i: token), as: :json
      expect(response).to have_http_status(200), "#{path}: #{response.body}"
    end
  ensure
    Setting.drive_enabled = false
  end

  it 'requires an authenticated user for per-user charts and refuses every per-user chart for a different account' do
    other = Fabricate(:account)
    Setting.drive_enabled = true

    post '/api/charts/user/notes', params: { userId: MisskeyCompat::MiId.encode(other.id), span: 'day', limit: 1 }, as: :json

    expect(response).to have_http_status(401)

    %w(drive following notes pv reactions).each do |name|
      post "/api/charts/user/#{name}", params: { i: token, userId: MisskeyCompat::MiId.encode(other.id), span: 'day', limit: 1 }, as: :json

      expect(response).to have_http_status(403), name
      expect(response.parsed_body[:error]).to include(code: 'PERMISSION_DENIED', kind: 'permission')
    end
  ensure
    Setting.drive_enabled = false
  end

  describe 'charts/user/following' do
    let(:account) { user.account }
    let(:target)  { Fabricate(:account) }

    before { Fabricate(:follow, account: account, target_account: target) }

    it 'suppresses the following counts when the follow graph is not exposed' do
      post '/api/charts/user/following', params: { i: token, userId: MisskeyCompat::MiId.encode(account.id), span: 'day', limit: 1 }, as: :json

      expect(response).to have_http_status(200)
      expect(response.parsed_body.dig(:local, :followings, :total)).to eq([0])
    end

    it 'returns the following counts when the follow graph is exposed' do
      Setting.misskey_compat_expose_follow_graph = true

      post '/api/charts/user/following', params: { i: token, userId: MisskeyCompat::MiId.encode(account.id), span: 'day', limit: 1 }, as: :json

      expect(response).to have_http_status(200)
      expect(response.parsed_body.dig(:local, :followings, :total)).to eq([1])
    ensure
      Setting.misskey_compat_expose_follow_graph = false
    end
  end

  it 'counts profile views from compat users/show per Misskey: unique viewers and visitors, never the owner' do
    owner = user.account
    viewer = Fabricate(:user)
    viewer_token = Fabricate(:accessible_access_token, resource_owner_id: viewer.id, scopes: 'read').token
    show = ->(params, headers = {}) { post '/api/users/show', params: params.merge(userId: MisskeyCompat::MiId.encode(owner.id)), headers: headers, as: :json }

    travel_to(Time.utc(2026, 7, 24, 11, 5)) { show.call({}, { 'REMOTE_ADDR' => '198.51.100.1' }) }
    show.call({ i: viewer_token })
    show.call({ i: viewer_token })
    show.call({ i: token })
    show.call({}, { 'REMOTE_ADDR' => '198.51.100.1' })
    show.call({}, { 'REMOTE_ADDR' => '198.51.100.2' })
    post '/api/users/show', params: { userId: MisskeyCompat::MiId.encode(Fabricate(:account, domain: 'remote.example').id) }, as: :json

    expect(MisskeyUserPageView.where(visitor: true).pluck(:viewer_key)).to all(match(/\A\h{64}\z/))

    post '/api/charts/user/pv', params: { i: token, userId: MisskeyCompat::MiId.encode(owner.id), span: 'hour', limit: 2 }, as: :json

    expect(response.parsed_body).to eq(
      'upv' => { 'user' => [1, 0], 'visitor' => [2, 1] },
      'pv' => { 'user' => [2, 0], 'visitor' => [2, 1] }
    )

    post '/api/charts/user/pv', params: { i: token, userId: MisskeyCompat::MiId.encode(owner.id), span: 'day', limit: 1 }, as: :json
    expect(response.parsed_body).to eq('upv' => { 'user' => [1], 'visitor' => [2] }, 'pv' => { 'user' => [2], 'visitor' => [3] })
  end
end
