# frozen_string_literal: true

class GrantFederationPermissionToMisskeyWebSignInTokens < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      execute <<~SQL.squish
        UPDATE misskey_access_grants
        SET permissions = array_append(permissions, 'read:federation'::character varying),
            updated_at = CURRENT_TIMESTAMP
        WHERE native_user_token = TRUE
          AND NOT ('read:federation' = ANY(permissions))
      SQL
    end
  end

  def down; end
end
