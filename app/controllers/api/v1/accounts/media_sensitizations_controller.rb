# frozen_string_literal: true

class Api::V1::Accounts::MediaSensitizationsController < Api::V1::Accounts::BaseController
  before_action -> { doorkeeper_authorize! :follow, :write, :'write:mutes' }
  before_action :require_user!
  before_action :set_account

  def create
    current_account.sensitize_media!(@account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  def destroy
    current_account.unsensitize_media!(@account)
    render json: @account, serializer: REST::RelationshipSerializer, relationships: relationships_presenter
  end

  private

  def relationships_presenter
    AccountRelationshipsPresenter.new([@account], current_user.account_id)
  end
end
