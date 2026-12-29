# frozen_string_literal: true

require 'rails_helper'
require Rails.root.join('db', 'migrate', '20261230021700_grant_federation_permission_to_misskey_web_sign_in_tokens.rb')

RSpec.describe GrantFederationPermissionToMisskeyWebSignInTokens do
  it 'adds read:federation once to existing web sign-ins without expanding application grants' do
    user = Fabricate(:user)
    web = MisskeyCompat::MiAuth.issue_native_token(user).misskey_access_grant
    previous_permissions = web.permissions - ['read:federation']
    web.update_columns(permissions: previous_permissions)
    app = MisskeyCompat::MiAuth.issue_token(user, permissions: previous_permissions).misskey_access_grant

    ActiveRecord::Migration.suppress_messages { 2.times { described_class.new.migrate(:up) } }

    expect(web.reload.permissions).to contain_exactly(*previous_permissions, 'read:federation')
    expect(app.reload.permissions).to eq(previous_permissions)
  end
end
