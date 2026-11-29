# frozen_string_literal: true

Fabricator(:account_media_sensitization) do
  account { Fabricate.build(:account) }
  target_account { Fabricate.build(:account) }
end
