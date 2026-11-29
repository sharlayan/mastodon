# frozen_string_literal: true

class CreateAccountMediaSensitizations < ActiveRecord::Migration[8.1]
  def change
    create_table :account_media_sensitizations do |t|
      t.belongs_to :account, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.belongs_to :target_account, null: false, foreign_key: { to_table: :accounts, on_delete: :cascade }

      t.timestamps
    end

    add_index :account_media_sensitizations, [:account_id, :target_account_id], unique: true, name: :index_account_media_sensitizations_on_account_and_target
  end
end
