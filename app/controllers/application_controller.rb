class ApplicationController < ActionController::Base
  # Only allow modern browsers supporting webp images, web push, badges, import maps, CSS nesting, and CSS :has.
  allow_browser versions: :modern

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes

  # enforce_session_idle_timeout must run BEFORE switch_locale: it can
  # reset_session on an expired session, and switch_locale's locale
  # resolution reads current_user, which memoizes @current_user from
  # whatever the session holds at that moment. If switch_locale ran first,
  # it would memoize the about-to-expire user, and require_login (also
  # wrapped by switch_locale, so it runs after) would then see that stale
  # memoized user and skip the redirect even though the session was reset.
  # switch_locale still wraps require_login and set_current_attributes, so
  # its redirect-with-flash and every other response render in the
  # resolved locale, not only a successful one.
  before_action :enforce_session_idle_timeout
  around_action :switch_locale
  before_action :require_login
  before_action :forbid_viewer_writes
  before_action :set_current_attributes

  helper_method :current_user, :admin?, :data_manager?, :data_exporter?, :viewer?, :can_write?

  private

  # Locale precedence: a signed-in user's saved preference, then whatever
  # was picked before signing in (or by an anonymous visitor), then
  # Japanese -- the sign-in screen opens in Japanese unless the visitor
  # switches it. I18n.default_locale stays English as the translation
  # fallback. Scoped with I18n.with_locale (not a bare `I18n.locale =`
  # assignment) so the change never leaks into another request handled by
  # the same thread/worker.
  ANONYMOUS_DEFAULT_LOCALE = :ja

  def switch_locale(&action)
    I18n.with_locale(resolve_locale, &action)
  end

  def resolve_locale
    current_user&.locale || session[:locale] || ANONYMOUS_DEFAULT_LOCALE
  end

  def current_user
    return @current_user if defined?(@current_user)

    @current_user = SessionUser.find(session)
  end

  # The session that itself changed the password keeps working.
  def refresh_password_fingerprint(user)
    session[:password_fingerprint] = user.session_fingerprint if user.id == session[:user_id]
  end

  def admin?
    current_user&.admin? || false
  end

  def data_manager?
    current_user&.data_manager? || false
  end

  # These two run as a before_action shared by every controller, so they
  # cannot use lazy `t(".key")` lookup -- the resolved scope would depend on
  # whichever controller/action happened to trigger the redirect. Fixed
  # `common.*` keys instead.
  def require_login
    return if current_user

    redirect_to login_path, alert: t("common.please_sign_in")
  end

  # Who may download patient data as CSV (see ExportsController): every
  # signed-in user, including the read-only viewer.
  def data_exporter?
    current_user.present?
  end

  def viewer?
    current_user&.viewer? || false
  end

  def can_write?
    current_user.present? && !viewer?
  end

  # A read-only viewer never reaches a writing action: every request other
  # than GET/HEAD, and the new/edit screens, are refused. Controllers a
  # viewer legitimately needs (sessions, locale, own account) skip this.
  def forbid_viewer_writes
    return unless viewer?
    return if (request.get? || request.head?) && !%w[new edit].include?(action_name)

    if request.format.json?
      head :forbidden
    else
      redirect_to root_path, alert: t("common.not_authorized")
    end
  end

  def require_data_exporter
    return if data_exporter?

    redirect_to root_path, alert: t("common.not_authorized")
  end

  def require_admin
    return if admin?

    redirect_to root_path, alert: t("common.not_authorized")
  end

  def require_data_manager
    return if data_manager?

    redirect_to root_path, alert: t("common.not_authorized")
  end

  # For masters that doctors may still register from a picker modal while
  # booking: a turbo-frame request (the picker / create-only modal) passes,
  # a full-page request (the standalone management screen) needs an admin.
  def require_admin_unless_modal
    require_admin unless turbo_frame_request?
  end

  def set_current_attributes
    Current.user = current_user
    Current.ip_address = request.remote_ip
  end

  def enforce_session_idle_timeout
    return unless session[:user_id]

    if SessionUser.idle?(session)
      expire_idle_session
      return
    end

    # Requests the browser makes by itself for live updates (X-Live-Update)
    # must not count as activity, or an unattended screen would never time out.
    session[:last_seen_at] = Time.current.to_i unless live_update_request?
  end

  def live_update_request?
    request.headers["X-Live-Update"].present?
  end

  def expire_idle_session
    timed_out_user = User.find_by(id: session[:user_id])
    ActionCable.server.remote_connections.where(current_user: timed_out_user).disconnect if timed_out_user
    reset_session
    record_access_log(user: timed_out_user, event: "timeout")
  end

  def record_access_log(user:, event:)
    AccessLog.create!(
      user: user,
      event: event,
      ip_address: request.remote_ip,
      user_agent: request.user_agent,
      last_url: request.original_url
    )
  end
end
