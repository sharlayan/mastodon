# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Misskey-compat moved accounts' do
  let(:user) { Fabricate(:user) }
  let(:token) { MisskeyCompat::MiAuth.issue_native_token(user).token }

  before do
    Setting.misskey_compat_enabled = true
    Setting.antenna_enabled = true
    Setting.chat_enabled = true
    Setting.clips_enabled = true
    Setting.drive_enabled = true
    Setting.pages_enabled = true
    user.account.update!(moved_to_account: Fabricate(:account))
  end

  after do
    Setting.misskey_compat_enabled = false
    Setting.antenna_enabled = false
    Setting.chat_enabled = false
    Setting.clips_enabled = false
    Setting.drive_enabled = false
    Setting.pages_enabled = false
  end

  it 'rejects endpoints marked prohibitMoved before looking up resources or starting work' do
    %w(
      antennas/create antennas/remove-note antennas/update
      channels/create channels/favorite channels/follow channels/unfavorite channels/unfollow
      channels/mute/create channels/mute/delete channels/mute/list
      chat/messages/create-to-room chat/messages/create-to-user chat/rooms/create chat/rooms/invitations/create
      clips/add-note clips/create clips/favorite clips/remove-note clips/unfavorite clips/update
      drive/files/create drive/files/upload-from-url
      flash/create flash/like flash/unlike flash/update
      following/create
      gallery/posts/create gallery/posts/like gallery/posts/unlike gallery/posts/update
      i/claim-achievement i/import-antennas i/import-blocking i/import-following i/import-muting i/import-user-lists i/pin
      mute/create renote-mute/create
      notes/create notes/drafts/count notes/drafts/create notes/drafts/delete notes/drafts/list notes/drafts/update
      notes/favorites/create notes/polls/vote notes/reactions/create
      pages/create pages/like pages/unlike pages/update
      users/lists/create users/lists/create-from-public users/lists/pull users/lists/push users/lists/update-membership
    ).each do |endpoint|
      post "/api/#{endpoint}", params: { i: token }, as: :json

      expect(response).to have_http_status(403), endpoint
      expect(response.parsed_body[:error]).to include(code: 'YOUR_ACCOUNT_MOVED', kind: 'permission', id: '56f20ec9-fd06-4fa5-841b-edd6d7d4fa31'), endpoint
    end
  end

  it 'keeps Drive browsing and file management available while blocking uploads even without persistent Drive' do
    oauth = Fabricate(:accessible_access_token, resource_owner_id: user.id, scopes: 'read write')
    post '/api/drive/files', params: { i: oauth.token }, as: :json
    expect(response).to have_http_status(200)

    post '/api/drive/folders/create', params: { i: oauth.token, name: 'Archive' }, as: :json
    expect(response).to have_http_status(200)

    reader = MisskeyCompat::MiAuth.issue_token(user, permissions: ['read:drive'])
    post '/api/drive/files/create', params: { i: reader.token }, as: :json
    expect(response).to have_http_status(403)
    expect(response.parsed_body.dig(:error, :code)).to eq('YOUR_ACCOUNT_MOVED')

    Setting.drive_enabled = false
    expect do
      post '/api/drive/files/create', params: { i: oauth.token, file: fixture_file_upload('attachment.jpg', 'image/jpeg') }
    end.to not_change(MediaAttachment, :count)

    expect(response).to have_http_status(403)
    expect(response.parsed_body.dig(:error, :code)).to eq('YOUR_ACCOUNT_MOVED')
  end
end
