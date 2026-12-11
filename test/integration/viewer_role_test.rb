require "test_helper"

class ViewerRoleTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as(users(:viewer))
    @patient = patients(:one)
    @hospitalization = hospitalizations(:one)
    @surgery = surgeries(:one)
    @case_database = CaseDatabase.first
  end

  test "viewer can read the main screens" do
    [
      root_path, patients_path, patient_path(@patient), hospitalization_path(@hospitalization),
      surgery_path(@surgery), case_databases_path, exports_path
    ].each do |path|
      get path
      assert_response :success, "expected #{path} to be readable"
    end
    get case_database_path(@case_database)
    assert_response :success
  end

  test "viewer is redirected from new and edit screens" do
    [ new_patient_path, edit_patient_path(@patient), new_reservation_path ].each do |path|
      get path
      assert_redirected_to root_path, "expected #{path} to be refused"
      assert_equal I18n.t("common.not_authorized", locale: :en), flash[:alert]
    end
  end

  test "viewer cannot write" do
    assert_no_difference "Patient.count" do
      post patients_path, params: { patient: { name: "X" } }
    end
    assert_redirected_to root_path

    patch hospitalization_path(@hospitalization), params: { hospitalization: { clinical_comment: "x" } }
    assert_redirected_to root_path

    assert_no_difference "Surgery.count" do
      delete surgery_path(@surgery)
    end
    assert_redirected_to root_path

    post case_database_entries_path(@case_database), params: { case_database_entry: { patient_id: @patient.id } }
    assert_redirected_to root_path

    patch confirm_hospitalization_path(@hospitalization)
    assert_redirected_to root_path
  end

  test "viewer JSON writes get 403" do
    patch hospitalization_path(@hospitalization, format: :json), params: { hospitalization: { clinical_comment: "x" } }, as: :json
    assert_response :forbidden
  end

  test "viewer may change own password, language and sign out" do
    patch account_path, params: { user: { current_password: "password", password: "newpassword1", password_confirmation: "newpassword1" } }
    assert_redirected_to account_path

    patch locale_path, params: { locale: "ja" }
    assert_response :redirect

    delete logout_path
    assert_redirected_to login_path
  end

  test "no write route reaches its action for a viewer" do
    exempt = %w[sessions locales accounts]
    params_for = {
      id: 1, patient_id: @patient.id, case_database_id: @case_database.id, team_id: Team.first.id,
      date: Date.current.iso8601
    }
    checked = 0
    Rails.application.routes.routes.each do |route|
      verb = route.verb
      next if verb.blank? || %w[GET HEAD].include?(verb)
      controller = route.defaults[:controller]
      next if controller.blank? || controller.start_with?("rails/", "active_storage", "action_mailbox", "turbo")
      next if exempt.include?(controller) || controller.start_with?("admin/")

      path = route.format(route.required_parts.index_with { |part| params_for.fetch(part) { 1 } })
      send(verb.downcase, path)
      assert_includes [ 302, 403 ], response.status, "#{verb} #{path} (#{controller}) was not refused"
      assert_equal root_url, response.location, "#{verb} #{path} should redirect to root" if response.status == 302
      checked += 1
    end
    assert_operator checked, :>, 40
  end

  test "viewer calendar and patient page hide write links" do
    get operations_calendar_path(start: hospitalizations(:one).scheduled_admission_date || Date.current)
    assert_response :success
    assert_select "a[href*='/reservations/new']", false
    assert_select "a[href*='/reservations/'][href$='/edit']", false

    get patient_path(@patient)
    assert_select "a[href=?]", edit_patient_path(@patient), false
    assert_select "form[action=?] input[name=_method][value=delete]", patient_path(@patient), false
    assert_select "a[href*='/reservations/new']", false
  end
end
