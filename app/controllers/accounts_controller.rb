class AccountsController < ApplicationController
  # A viewer may still manage their own account and password.
  skip_before_action :forbid_viewer_writes

  def show
    @user = current_user
  end

  def update
    @user = current_user

    if password_change_requested? || login_id_change_requested?
      return render_password_change_error(:password_confirmation, :blank) if password_change_requested? && new_password_confirmation.to_s.empty?
      return render_password_change_error(:current_password, :incorrect) unless @user.authenticate(current_password_param)
    end

    if @user.update(account_params)
      refresh_password_fingerprint(@user)
      redirect_to account_path, notice: t(".success_notice")
    else
      render :show, status: :unprocessable_entity
    end
  end

  private

  # Anything non-empty counts, whitespace included: `present?` here once let
  # a blank-looking password skip the current-password check.
  def password_change_requested?
    !new_password.to_s.empty? || !new_password_confirmation.to_s.empty?
  end

  def login_id_change_requested?
    return false unless params.dig(:user, :login_id)

    User.normalize_value_for(:login_id, params.dig(:user, :login_id).to_s) != @user.login_id
  end

  def new_password
    params.dig(:user, :password)
  end

  def new_password_confirmation
    params.dig(:user, :password_confirmation)
  end

  def current_password_param
    params.dig(:user, :current_password).to_s
  end

  def render_password_change_error(attribute, message)
    @user.errors.add(attribute, message)
    render :show, status: :unprocessable_entity
  end

  def account_params
    params.expect(user: [ :name, :login_id, :password, :password_confirmation ])
  end
end
