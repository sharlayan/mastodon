# frozen_string_literal: true

module Sharlayan::ViewerMediaSensitization
  private

  def sensitized_by_viewer?(author_account_id)
    viewer = scope.is_a?(User) ? scope.account : nil
    return false if viewer.nil? || viewer.id == author_account_id

    viewer.media_sensitized_account_ids.include?(author_account_id)
  end
end
