require "test_helper"

# Removing a surgery's related diagnosis writes one audit event on the
# surgery (so its EditVersion moves) on every path, and sends the live signal.
class DiagnosisLinkRemovalAuditTest < ActionDispatch::IntegrationTest
  include LiveUpdateTestHelper

  def removal_events(surgery)
    AuditEvent.where(auditable_type: "Surgery", auditable_id: surgery.id).select do |event|
      event.change_data.any? do |key, (before, after)|
        key.match?(/\Asurgery_diagnosis_link\[\d+\]\.patient_diagnosis_id\z/) && before && after.nil?
      end
    end
  end

  def assert_one_removal(surgery, link_id, patient_diagnosis_id)
    events = removal_events(surgery)
    assert_equal 1, events.size
    assert_equal "update", events.first.action
    assert_equal({ "surgery_diagnosis_link[#{link_id}].patient_diagnosis_id" => [ patient_diagnosis_id, nil ] }, events.first.change_data)
  end

  # Surgery one linked to its hospitalization, with its one diagnosis link.
  def linked_surgery
    surgery = surgeries(:one)
    surgery.update!(hospitalization: hospitalizations(:one))
    [ surgery, surgery.surgery_diagnosis_links.sole ]
  end

  test "assigning fewer diagnosis ids records the removal and signals the surgery" do
    surgery = surgeries(:one)
    link = surgery.surgery_diagnosis_links.sole

    records = live_records { surgery.update!(patient_diagnosis_ids: []) }

    assert_one_removal(surgery, link.id, link.patient_diagnosis_id)
    assert_includes records, "Surgery:#{surgery.id}"
  end

  test "the surgery form records a removed diagnosis, and another open form is warned" do
    surgery, link = linked_surgery
    get edit_surgery_url(surgery)
    token = css_select("input[name=edit_version]").first["value"]

    patch surgery_url(surgery), params: { surgery: { patient_diagnosis_ids: [ "" ] } }

    assert_one_removal(surgery, link.id, link.patient_diagnosis_id)

    patch surgery_url(surgery), params: { surgery: { patient_diagnosis_ids: [ link.patient_diagnosis_id.to_s ] }, edit_version: token }
    assert_response :unprocessable_entity
    assert_empty surgery.reload.patient_diagnoses
  end

  test "the reservation form records a removed diagnosis" do
    surgery, link = linked_surgery
    hospitalization = surgery.hospitalization
    hospitalization.update_columns(purpose: "surgery")
    row = hospitalization.hospitalization_diagnoses.create!(diagnosis: link.patient_diagnosis.diagnosis)

    patch reservation_url(hospitalization), params: { reservation: {
      hospitalization: { reason: "Changed" },
      diagnoses: { "0" => { id: row.id, diagnosis_id: row.diagnosis_id, laterality: "right", _destroy: "1" } }
    } }

    assert_response :redirect
    assert_one_removal(surgery, link.id, link.patient_diagnosis_id)
  end

  test "moving the hospitalization to another patient records the replaced link" do
    surgery, link = linked_surgery

    assert surgery.hospitalization.update(patient: patients(:three)), surgery.hospitalization.errors.full_messages.to_sentence

    assert_one_removal(surgery, link.id, link.patient_diagnosis_id)
  end

  test "moving a surgery to another patient records the removed link" do
    surgery = surgeries(:one)
    link = surgery.surgery_diagnosis_links.sole

    patch surgery_url(surgery), params: { surgery: { patient_id: patients(:two).id, patient_diagnosis_ids: [ "" ] } }

    assert_response :redirect
    assert_one_removal(surgery, link.id, link.patient_diagnosis_id)
  end

  test "a save that is refused records nothing" do
    surgery = surgeries(:one)

    assert_no_difference "AuditEvent.count" do
      patch surgery_url(surgery), params: { surgery: { patient_diagnosis_ids: [ "" ], anesthesia_method: "" } }
    end
    assert_response :unprocessable_entity
    assert_equal 1, surgery.surgery_diagnosis_links.count
  end

  test "deleting a surgery or a patient writes no link events" do
    surgery = surgeries(:one)
    surgery.patient_diagnoses.load
    surgery.destroy!
    assert_empty removal_events(surgery)

    other = surgeries(:two)
    assert other.patient.destroy, other.patient.errors.full_messages.to_sentence
    assert_empty removal_events(other)
  end

  # The same association pattern on the other audited join rows (no screen
  # writes through these today).
  test "removing through a hospitalization's diagnoses records the removed row" do
    hospitalization = hospitalizations(:one)
    version = EditVersion.for(hospitalization)

    hospitalization.diagnoses = hospitalization.diagnoses.to_a.drop(1)

    assert_operator EditVersion.for(hospitalization), :>, version
  end

  test "removing through a surgery's selected procedures records the removed row" do
    surgery = surgeries(:one)
    version = EditVersion.for(surgery)

    surgery.selected_surgery_procedures = surgery.selected_surgery_procedures.to_a.drop(1)

    assert_operator EditVersion.for(surgery), :>, version
  end
end
