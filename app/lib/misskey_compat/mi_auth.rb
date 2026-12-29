# frozen_string_literal: true

module MisskeyCompat::MiAuth
  SESSION_TTL = 5.minutes
  APP_NAME = 'Misskey (MiAuth)'
  TOKEN_SCOPE = 'misskey'
  TOKEN_TTL = 30.days
  TOKEN_REFRESH_INTERVAL = 1.day
  CLIENT_NAME_LIMIT = 200
  CLIENT_DESCRIPTION_LIMIT = 2_000
  UNSAFE_CALLBACK_SCHEMES = %w(http javascript file data mailto tel vbscript).freeze
  SUPPORTED_PERMISSIONS = %w(
    read:account write:account
    read:blocks write:blocks
    read:channels write:channels
    read:chat write:chat
    read:drive write:drive
    read:favorites write:favorites
    read:federation
    read:following write:following
    read:invite-codes write:invite-codes
    read:mutes write:mutes
    write:notes
    read:notifications write:notifications
    read:reactions write:reactions
    write:votes
    read:pages write:pages
    read:page-likes write:page-likes
    read:clip-favorite write:clip-favorite
    read:gallery write:gallery
    read:gallery-likes write:gallery-likes
    read:flash write:flash
    read:flash-likes write:flash-likes
    write:report-abuse
  ).freeze

  module_function

  def redis_key(session)
    "misskey_compat:miauth:#{session}"
  end

  def valid_session?(session)
    value = session.to_s
    value.length <= 64 && value.match?(/\A[0-9a-fA-F-]+\z/) && value.delete('-').length >= 32
  end

  def legacy_token?(token)
    miauth_token?(token) && token.misskey_access_grant.nil?
  end

  def miauth_token?(token)
    name = token.application&.name.to_s
    name == APP_NAME || name.start_with?("#{APP_NAME}:")
  end

  def safe_callback?(callback)
    return false if callback.blank?

    uri = Addressable::URI.parse(callback)
    scheme = uri.scheme&.downcase
    return false if scheme.blank? || UNSAFE_CALLBACK_SCHEMES.include?(scheme) || uri.userinfo.present?

    scheme != 'https' || uri.host.present?
  rescue Addressable::URI::InvalidURIError
    false
  end

  def application(name: nil, callback: nil)
    identity = Digest::SHA256.hexdigest([name, callback].join("\0"))[0, 16]
    display_name = name.to_s.strip.presence || 'Unnamed client'
    application_name = "#{APP_NAME}: #{display_name.truncate(ApplicationExtension::APP_NAME_LIMIT - APP_NAME.length - identity.length - 5)} [#{identity}]"

    Doorkeeper::Application.where.missing(:misskey_app).find_or_initialize_by(name: application_name).tap do |app|
      app.redirect_uri ||= Doorkeeper.config.native_redirect_uri
      app.scopes = TOKEN_SCOPE
      app.save! if app.changed?
    end
  end

  def normalize_permissions(permission)
    values = permission.is_a?(Array) ? permission : permission.to_s.split(',')
    values.map { |value| value.to_s.strip }.compact_blank.uniq & SUPPORTED_PERMISSIONS
  end

  def display_name(application)
    application&.name.to_s.delete_prefix("#{APP_NAME}: ").sub(/ \[\h{16}\]\z/, '')
  end

  def issue_native_token(user)
    issue_token(user, name: 'Misskey web sign-in', permissions: SUPPORTED_PERMISSIONS, native_user_token: true)
  end

  def issue_token(user, permission: nil, name: nil, callback: nil, permissions: nil, native_user_token: false, description: nil, icon_url: nil)
    normalized_permissions = normalize_permissions(permissions || permission)

    Doorkeeper::AccessToken.transaction do
      token = Doorkeeper::AccessToken.create!(
        application: application(name: name, callback: callback),
        resource_owner_id: user.id,
        scopes: TOKEN_SCOPE,
        expires_in: TOKEN_TTL.to_i,
        use_refresh_token: false
      )
      token.create_misskey_access_grant!(permissions: normalized_permissions, native_user_token: native_user_token, name: name.to_s.strip.presence&.truncate(CLIENT_NAME_LIMIT), description: description&.truncate(CLIENT_DESCRIPTION_LIMIT), icon_url: icon_url)
      token
    end
  end

  def issue_app_token(user, application)
    Doorkeeper::AccessToken.transaction do
      token = Doorkeeper::AccessToken.create!(
        application: application,
        resource_owner_id: user.id,
        scopes: TOKEN_SCOPE,
        expires_in: TOKEN_TTL.to_i,
        use_refresh_token: false
      )
      raw_token = token.token
      token.update_columns(token: app_token_hash(raw_token, application))
      token.create_misskey_access_grant!(permissions: normalize_permissions(application.misskey_app.permission), name: application.name)
      raw_token
    end
  end

  def app_token_hash(raw_token, application)
    Digest::SHA256.hexdigest("#{raw_token}#{application.secret}")
  end

  def refresh_token_expiry!(token, request, clock: Time)
    now = clock.now.utc
    return if token.last_used_at.present? && token.last_used_at >= now - TOKEN_REFRESH_INTERVAL

    expires_in = [(now + TOKEN_TTL - token.created_at).ceil, token.expires_in.to_i].max
    token.update_columns(expires_in: expires_in, last_used_at: now, last_used_ip: request.remote_ip)
  end
end
