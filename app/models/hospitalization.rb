class Hospitalization < ApplicationRecord
  include Auditable
  include LiveUpdatable
  include ConfigurableRequiredFields
  include TeamAssignable

  # Only the valid DB keys live here now -- labels are looked up from
  # config/locales/*.yml (models.hospitalization.*_options) so they render in
  # the current locale. Adding a new option only ever means: add the key here
  # and add its label to both locale files.
  OUTCOME_KEYS = %w[recovered improved unchanged worsened transferred died].freeze
  DISCHARGE_DESTINATION_KEYS = %w[home hospital facility death other].freeze
  RESERVATION_STATUS_KEYS = %w[
    requested waiting date_fixed surgery_date_fixed admitted admitted_other_dept on_hold discharged
  ].freeze
  PURPOSE_KEYS = %w[surgery examination chemotherapy chemoradiotherapy other].freeze
  # Purposes that record a treatment protocol (ChemotherapyProtocol); for any
  # other purpose the protocol is cleared.
  PROTOCOL_PURPOSE_KEYS = %w[chemotherapy chemoradiotherapy].freeze
  ADMIN_STATUS_KEYS = %w[unconfirmed confirmed].freeze
  # Whether the patient was already in hospital under another department:
  # transferred in to this one, or operated on without ever being transferred.
  TRANSFER_STATUS_KEYS = %w[none transferred_in operated_without_transfer].freeze

  # The index page's single "Status" filter mixes two kinds of condition: the
  # derived in_hospital/discharged state, and reservation-workflow shortcuts
  # (upcoming/waiting/unconfirmed/recently_updated/referred). Keeping them as
  # one list (rather than a second dropdown) matches the existing filter bar
  # layout that filter_bar_layout_test pins down.
  STATUS_FILTER_KEYS = %w[
    in_hospital discharged upcoming waiting unconfirmed recently_updated referred
  ].freeze

  WAITING_RESERVATION_STATUSES = %w[requested waiting on_hold].freeze
  RECENTLY_UPDATED_WITHIN = 2.days

  # Ids of surgeries the caller saves itself right after this record (the
  # reservation form does); a patient change does not move those. Not
  # persisted, never a param.
  attr_accessor :surgeries_saved_by_caller

  belongs_to :patient
  # The department a transferred patient came from; required exactly when
  # transfer_status is not "none" (see clear_source_department_without_transfer).
  belongs_to :source_department, class_name: "Department", optional: true
  # The treatment protocol (regimen); only for PROTOCOL_PURPOSE_KEYS, cleared
  # otherwise (see clear_protocol_without_protocol_purpose).
  belongs_to :chemotherapy_protocol, optional: true
  # Users: the doctor the reservation is for, and whoever entered the record
  # (set from Current.user on create, never from params).
  belongs_to :reservation_doctor, class_name: "User", optional: true
  belongs_to :created_by, class_name: "User", optional: true
  has_many :surgeries, dependent: :nullify
  has_many :hospitalization_diagnoses, -> { order(:id) }, dependent: :destroy, inverse_of: :hospitalization
  has_many :diagnoses, through: :hospitalization_diagnoses, dependent: :destroy # see Surgery#patient_diagnoses
  accepts_nested_attributes_for :hospitalization_diagnoses,
                                allow_destroy: true,
                                reject_if: ->(attributes) { attributes["diagnosis_id"].blank? }

  # The free-text reason only carries information for "other"; the other
  # purposes already say why the patient is admitted. An existing reason is
  # never wiped when the purpose changes.
  validates :reason, presence: true, if: -> { purpose == "other" }
  validates :planned_days, numericality: { greater_than: 0, only_integer: true }, allow_nil: true
  validates :outcome, inclusion: { in: OUTCOME_KEYS }, allow_blank: true
  validates :discharge_destination, inclusion: { in: DISCHARGE_DESTINATION_KEYS }, allow_blank: true
  validates :reservation_status, inclusion: { in: RESERVATION_STATUS_KEYS }
  validates :purpose, inclusion: { in: PURPOSE_KEYS }
  validates :admin_status, inclusion: { in: ADMIN_STATUS_KEYS }
  validates :transfer_status, inclusion: { in: TRANSFER_STATUS_KEYS }
  validates :source_department, presence: true, if: :transferred?
  validate :valid_date_values
  validate :admission_date_or_scheduled_admission_date_required
  validate :must_have_at_least_one_diagnosis
  validate :no_duplicate_diagnoses
  validate :discharge_date_on_or_after_admission_date
  validate :scheduled_surgery_date_on_or_after_scheduled_admission_date
  validate :scheduled_procedure_date_on_or_after_scheduled_admission_date
  validate :outcome_required_when_discharged
  validate :discharge_fields_require_discharge_date
  validate :no_overlapping_hospitalization_period

  # A non-admin's update always drops back to "unconfirmed", regardless of
  # whether admin_status itself was touched (it is not even in the
  # controller's strong parameters, so this is the actual enforcement point).
  # Only an admin (via the #confirm action) can make it "confirmed". A save
  # with no Current.user (console, seeds, background jobs) is treated as a
  # trusted system actor and left alone.
  before_update :reset_admin_status_for_non_admin_update,
                unless: -> { Current.user.nil? || Current.user.admin? }

  # The snapshot records what the patient looked like at reservation time, so
  # it is only (re)captured when the patient link itself is established or
  # changes -- never on an ordinary field edit, or it would silently drift
  # away from being a point-in-time record.
  before_save :capture_patient_snapshot, if: -> { new_record? || patient_id_changed? }
  # Surgeries belong to the hospitalization's patient, so they follow it to a
  # new one in the same transaction (a failure rolls the whole save back).
  after_save :move_surgeries_to_new_patient, if: -> { saved_change_to_patient_id? && !previously_new_record? }

  before_validation :clear_source_department_without_transfer
  before_validation :clear_protocol_without_protocol_purpose
  # A chosen doctor supersedes the historical free text.
  before_validation :drop_legacy_reservation_doctor_name, if: -> { reservation_doctor_id.present? }
  # Always the signed-in user (nil for console/seeds), so a rebooked copy
  # belongs to whoever rebooked it rather than inheriting the original's.
  before_create { self.created_by = Current.user }

  # No default_scope: it would fight the deleted list, restore, and admin
  # tooling, which all need to see discarded records. Every other read path
  # (index, LedgerStatistics, jbuilder, associations shown to end users) has
  # to opt in to .active explicitly.
  scope :active, -> { where(deleted_at: nil) }
  scope :discarded, -> { where.not(deleted_at: nil) }
  scope :discharged, -> { where.not(discharge_date: nil) }
  scope :in_hospital, -> { where(discharge_date: nil).where(admission_date: ..Date.current) }
  scope :upcoming, -> { where("COALESCE(admission_date, scheduled_admission_date) >= ?", Date.current) }
  scope :waiting, -> { where(reservation_status: WAITING_RESERVATION_STATUSES) }
  scope :unconfirmed, -> { where(admin_status: "unconfirmed") }
  scope :recently_updated, -> { where("updated_at >= ?", RECENTLY_UPDATED_WITHIN.ago) }
  scope :referred, -> { where.not(referred_from: [ nil, "" ]) }
  # Reservation-stage hospitalizations only carry scheduled_admission_date, so
  # the effective admission date (actual if present, otherwise scheduled) is
  # what a date-range filter or sort should compare against.
  scope :admitted_between, ->(from, to) {
    scope = all
    scope = scope.where("COALESCE(admission_date, scheduled_admission_date) >= ?", from) if from.present?
    scope = scope.where("COALESCE(admission_date, scheduled_admission_date) <= ?", to) if to.present?
    scope
  }

  # Each *_options method returns a key => localized-label Hash, built fresh
  # from the current I18n.locale on every call (never memoized/frozen, since
  # the label must follow the request's locale). The matching *_form_options
  # method's own [label, key] shape is unchanged from before the i18n
  # conversion, so existing view/form call sites keep working as-is.
  # Admissions per day for the given dates, keyed by the effective admission
  # date (actual if present, otherwise scheduled): each hospitalization counts
  # once, on that one day. A single group(...).count query however many dates
  # there are. The Arel #in (rather than interpolating into a string) keeps
  # `dates` bound, which is also what Brakeman wants.
  def self.admission_counts_on(dates)
    date_sql = Arel.sql("COALESCE(hospitalizations.admission_date, hospitalizations.scheduled_admission_date)")
    counts = active.where(date_sql.in(dates)).group(date_sql).count

    counts.transform_keys { |date| date.is_a?(Date) ? date : Date.parse(date.to_s) }
  end

  def self.outcome_options
    OUTCOME_KEYS.index_with { |key| I18n.t("models.hospitalization.outcome_options.#{key}") }
  end

  def self.discharge_destination_options
    DISCHARGE_DESTINATION_KEYS.index_with { |key| I18n.t("models.hospitalization.discharge_destination_options.#{key}") }
  end

  def self.reservation_status_options
    RESERVATION_STATUS_KEYS.index_with { |key| I18n.t("models.hospitalization.reservation_status_options.#{key}") }
  end

  def self.purpose_options
    PURPOSE_KEYS.index_with { |key| I18n.t("models.hospitalization.purpose_options.#{key}") }
  end

  def self.transfer_status_options
    TRANSFER_STATUS_KEYS.index_with { |key| I18n.t("models.hospitalization.transfer_status_options.#{key}") }
  end

  def self.admin_status_options
    ADMIN_STATUS_KEYS.index_with { |key| I18n.t("models.hospitalization.admin_status_options.#{key}") }
  end

  def self.status_filter_options
    STATUS_FILTER_KEYS.index_with { |key| I18n.t("models.hospitalization.status_filter_options.#{key}") }
  end

  def self.outcome_form_options
    outcome_options.map { |k, v| [ v, k ] }
  end

  def self.discharge_destination_form_options
    discharge_destination_options.map { |k, v| [ v, k ] }
  end

  def self.reservation_status_form_options
    reservation_status_options.map { |k, v| [ v, k ] }
  end

  def self.purpose_form_options
    purpose_options.map { |k, v| [ v, k ] }
  end

  def self.admin_status_form_options
    admin_status_options.map { |k, v| [ v, k ] }
  end

  def self.transfer_status_form_options
    transfer_status_options.map { |k, v| [ v, k ] }
  end

  def self.status_filter_form_options
    status_filter_options.map { |k, v| [ v, k ] }
  end

  def self.filtered(keyword: nil, diagnosis_id: nil, status: nil, admitted_from: nil, admitted_to: nil)
    scope = active

    if keyword.present?
      scope = scope.joins(:patient).where(
        like_condition("patients.name", "patients.hospital_id", "hospitalizations.reason"),
        pattern: like_pattern(keyword)
      )
    end

    if diagnosis_id.present?
      scope = scope.joins(:hospitalization_diagnoses)
                   .where(hospitalization_diagnoses: { diagnosis_id: diagnosis_id })
                   .distinct
    end

    case status
    when "in_hospital" then scope = scope.in_hospital
    when "discharged" then scope = scope.discharged
    when "upcoming" then scope = scope.upcoming
    when "waiting" then scope = scope.waiting
    when "unconfirmed" then scope = scope.unconfirmed
    when "recently_updated" then scope = scope.recently_updated
    when "referred" then scope = scope.referred
    end

    scope.admitted_between(admitted_from, admitted_to)
  end

  def diagnosis_names_display
    active_hospitalization_diagnoses.filter_map(&:diagnosis_name).join(I18n.t("common.list_separator")).presence || "-"
  end

  def active_hospitalization_diagnoses
    hospitalization_diagnoses.reject(&:marked_for_destruction?)
  end

  # The actual admission_date once the patient has checked in; falls back to
  # the scheduled_admission_date while the hospitalization is still a
  # reservation. Overlap/period validations and sorting/filtering are all
  # expressed in terms of this single effective date.
  def effective_admission_date
    admission_date || scheduled_admission_date
  end

  # Fields a site requires only for this hospitalization's purpose
  # (required_fields.hospitalization_by_purpose in the site config).
  def self.conditional_required_attributes_for(purpose: nil, **)
    purpose.present? ? SiteConfig.current.required_fields_for_purpose(purpose) : []
  end

  def conditional_required_options
    { purpose: purpose }
  end

  # The date that decides which team term's members apply: the scheduled
  # surgery, else the scheduled procedure, else the (scheduled) admission.
  def team_display_date
    scheduled_surgery_date || scheduled_procedure_date || effective_admission_date
  end

  # Whether this hospitalization's purpose records a treatment protocol.
  def uses_chemotherapy_protocol?
    PROTOCOL_PURPOSE_KEYS.include?(purpose)
  end

  def transferred?
    transfer_status.present? && transfer_status != "none"
  end

  def transfer_status_label
    self.class.transfer_status_options[transfer_status] || transfer_status
  end

  # The reservation doctor as shown to people: the linked user's name, else the
  # free text carried over from before doctors were users, else nil.
  def reservation_doctor_display
    reservation_doctor&.name.presence || reservation_doctor_legacy_name.presence
  end

  def deleted?
    deleted_at.present?
  end

  # Logical delete only, so a restore puts everything back exactly as it was.
  # Skips validations on purpose: a record that no longer passes (e.g. a
  # required field added to the site config later) must still be deletable.
  # Callbacks still run, so the audit trail and the non-admin status reset
  # behave as for any other update.
  def discard!
    self.deleted_at = Time.current
    save!(validate: false)
  end

  # Returns false (errors set) when the record no longer validates.
  def restore
    update(deleted_at: nil)
  end

  def restore!
    update!(deleted_at: nil)
  end

  def discharged?
    discharge_date.present?
  end

  def in_hospital?
    admission_date.present? && admission_date <= Date.current && discharge_date.blank?
  end

  def length_of_stay
    return nil unless discharged? && admission_date.present?

    (discharge_date - admission_date).to_i + 1
  end

  def days_since_admission
    return nil unless in_hospital?

    (Date.current - admission_date).to_i + 1
  end

  # status_label is a derived read of the actual state (has the patient
  # checked in, are they discharged) and is intentionally independent from
  # reservation_status, which is a separate, user-selected field.
  def status_label
    return I18n.t("models.hospitalization.status_label.discharged") if discharged?
    return I18n.t("models.hospitalization.status_label.in_hospital") if in_hospital?

    I18n.t("models.hospitalization.status_label.scheduled")
  end

  def outcome_label
    self.class.outcome_options[outcome] || "-"
  end

  def discharge_destination_label
    self.class.discharge_destination_options[discharge_destination] || "-"
  end

  def to_s
    "#{patient} (#{period_display})"
  end

  # Patient-scoped contexts (e.g. the surgery form's hospitalization picker,
  # once the patient is already fixed by the picker above it) don't need the
  # patient name that #to_s prefixes -- just the period.
  def period_display
    date_not_set = I18n.t("models.hospitalization.to_s.date_not_set")
    in_hospital = I18n.t("models.hospitalization.to_s.in_hospital")
    "#{effective_admission_date || date_not_set} - #{discharge_date || in_hospital}"
  end

  # Builds (and saves) a fresh "requested" reservation from this one, for the
  # common "patient needs to be rebooked" workflow. Actuals, discharge info,
  # admin confirmation, and surgery links intentionally do not carry over;
  # the diagnoses at admission do, since altocumulus keeps those in their own
  # table rather than a single string column.
  def rebook(scheduled_admission_date:)
    copy = dup
    copy.admission_date = nil
    copy.discharge_date = nil
    copy.outcome = nil
    copy.discharge_destination = nil
    copy.deleted_at = nil
    copy.reservation_status = "requested"
    copy.admin_status = "unconfirmed"
    copy.submitted_on = Date.current
    copy.scheduled_admission_date = scheduled_admission_date
    copy.scheduled_surgery_date = nil
    copy.scheduled_procedure_date = nil
    copy.hospitalization_diagnoses_attributes =
      active_hospitalization_diagnoses.map { |hd| { diagnosis_id: hd.diagnosis_id } }
    copy.save
    copy
  end


  def live_update_dates
    live_update_values(*LiveUpdatable::HOSPITALIZATION_DATE_COLUMNS) + surgeries.pluck(:surgery_date)
  end

  def live_update_records
    [ live_update_key("Hospitalization", id) ] +
      live_update_values(:patient_id).map { |pid| live_update_key("Patient", pid) } +
      surgeries.pluck(:id).map { |sid| live_update_key("Surgery", sid) }
  end

  private

    def clear_source_department_without_transfer
      self.source_department = nil unless transferred?
    end

    def clear_protocol_without_protocol_purpose
      self.chemotherapy_protocol = nil unless uses_chemotherapy_protocol?
    end

    def drop_legacy_reservation_doctor_name
      self.reservation_doctor_legacy_name = nil
    end

    def reset_admin_status_for_non_admin_update
      self.admin_status = "unconfirmed"
    end

    def capture_patient_snapshot
      unless patient
        self.patient_name_snapshot = nil
        self.patient_age_snapshot = nil
        self.patient_sex_snapshot = nil
        return
      end

      self.patient_name_snapshot = patient.name
      self.patient_age_snapshot = patient.age
      self.patient_sex_snapshot = patient.sex
    end

    def diagnosis_ids_in_use
      active_hospitalization_diagnoses.filter_map(&:diagnosis_id)
    end

    def must_have_at_least_one_diagnosis
      return if diagnosis_ids_in_use.any?

      errors.add(:hospitalization_diagnoses, :must_include_at_least_one_diagnosis)
    end

    def no_duplicate_diagnoses
      ids = diagnosis_ids_in_use
      return if ids.uniq.size == ids.size

      errors.add(:hospitalization_diagnoses, :no_duplicate_diagnoses)
    end

    def discharge_date_on_or_after_admission_date
      return if discharge_date.blank? || admission_date.blank?
      return if discharge_date >= admission_date

      errors.add(:discharge_date, :must_be_on_or_after_admission_date)
    end

    def scheduled_surgery_date_on_or_after_scheduled_admission_date
      return if scheduled_surgery_date.blank? || scheduled_admission_date.blank?
      return if scheduled_surgery_date >= scheduled_admission_date

      errors.add(:scheduled_surgery_date, :must_be_on_or_after_scheduled_admission_date)
    end

    def scheduled_procedure_date_on_or_after_scheduled_admission_date
      return if scheduled_procedure_date.blank? || scheduled_admission_date.blank?
      return if scheduled_procedure_date >= scheduled_admission_date

      errors.add(:scheduled_procedure_date, :must_be_on_or_after_scheduled_admission_date)
    end

    def outcome_required_when_discharged
      return if discharge_date.blank?
      return if outcome.present?

      errors.add(:outcome, :blank)
    end

    def discharge_fields_require_discharge_date
      return if discharge_date.present?

      errors.add(:outcome, :requires_discharge_date) if outcome.present?
      if discharge_destination.present?
        errors.add(:discharge_destination, :requires_discharge_date)
      end
    end

    def admission_date_or_scheduled_admission_date_required
      return if admission_date.present? || scheduled_admission_date.present?

      errors.add(:admission_date, :or_scheduled_admission_date_required)
    end

    # scheduled_admission_date, scheduled_surgery_date, scheduled_procedure_date, admission_date, and discharge_date all mean
    # "undecided" when left blank, but a string that fails to parse into a
    # date (e.g. a typo) should surface as an error rather than silently
    # becoming nil. Comparing the raw pre-cast value against the cast value
    # tells the two cases apart.
    def valid_date_values
      %i[scheduled_admission_date scheduled_surgery_date scheduled_procedure_date admission_date discharge_date].each do |field|
        raw = public_send("#{field}_before_type_cast")
        errors.add(field, :not_a_valid_date) if raw.present? && public_send(field).nil?
      end
    end

    # Which field carries the "when" of this hospitalization for error
    # reporting: the actual admission_date once set, otherwise the scheduled
    # one during the reservation stage.
    def effective_admission_date_field
      admission_date.present? ? :admission_date : :scheduled_admission_date
    end

    # Moves every linked surgery to the new patient. Its links to the previous
    # patient's diagnoses are replaced by the new patient's record for the same
    # diagnosis and laterality (reused, else created with the old date); the
    # previous patient's records themselves are never touched. Surgeries are
    # saved normally, so validations and the audit trail apply.
    def move_surgeries_to_new_patient
      saved_by_caller = Array(surgeries_saved_by_caller)
      surgeries.reload.each do |surgery|
        next if saved_by_caller.include?(surgery.id)

        surgery.hospitalization = self
        surgery.patient_id = patient_id
        surgery.patient_diagnoses = surgery.patient_diagnoses.map { |pd| patient_diagnosis_for_new_patient(pd) }.uniq
        next if surgery.save

        errors.add(:patient_id, :surgeries_cannot_move)
        raise ActiveRecord::RecordInvalid.new(self)
      end
    rescue ActiveRecord::RecordInvalid => e
      raise if e.record.equal?(self)

      errors.add(:patient_id, :surgeries_cannot_move)
      raise ActiveRecord::RecordInvalid.new(self)
    end

    def patient_diagnosis_for_new_patient(patient_diagnosis)
      return patient_diagnosis if patient_diagnosis.patient_id == patient_id

      PatientDiagnosis.reuse_or_create_for(patient_id: patient_id, diagnosis_id: patient_diagnosis.diagnosis_id,
                                           laterality: patient_diagnosis.laterality, diagnosed_on: patient_diagnosis.diagnosed_on)
    end

    # Last day a stay-in-the-making covers: the discharge date; open-ended
    # (nil) once actually admitted; for a reservation only, the latest of its
    # planned stay, surgery date and procedure date (its own day at least).
    # Keep in step with OVERLAP_PERIOD_END_SQL below; the pair test in
    # test/models/hospitalization_test.rb checks that they agree.
    def overlap_period_end
      return discharge_date if discharge_date.present?
      return nil if admission_date.present?

      planned_end = scheduled_admission_date + (planned_days - 1) if scheduled_admission_date && planned_days
      [ scheduled_admission_date, planned_end, scheduled_surgery_date, scheduled_procedure_date ].compact.max
    end

    # The same period end, as SQL over the stored rows. MAX(a, b, ...) is NULL
    # when any argument is NULL, hence the COALESCEs back to the start day.
    # Keep in step with #overlap_period_end above (checked by the pair test in
    # test/models/hospitalization_test.rb).
    OVERLAP_PERIOD_END_SQL = <<~SQL.squish.freeze
      CASE
        WHEN discharge_date IS NOT NULL THEN discharge_date
        WHEN admission_date IS NOT NULL THEN NULL
        ELSE MAX(
          scheduled_admission_date,
          COALESCE(date(scheduled_admission_date, '+' || (planned_days - 1) || ' days'), scheduled_admission_date),
          COALESCE(scheduled_surgery_date, scheduled_admission_date),
          COALESCE(scheduled_procedure_date, scheduled_admission_date)
        )
      END
    SQL

    # Stands in for "no end" so the stored period end is evaluated once.
    OPEN_ENDED_DATE = "9999-12-31".freeze

    def no_overlapping_hospitalization_period
      return if patient_id.blank? || effective_admission_date.blank?
      return if deleted?

      scope = Hospitalization.active.where(patient_id: patient_id)
      scope = scope.where.not(id: id) if persisted?
      conflict = scope.where(
        "(:end_date IS NULL OR COALESCE(admission_date, scheduled_admission_date) <= :end_date) AND " \
        "COALESCE((#{OVERLAP_PERIOD_END_SQL}), :open_end) >= :start_date",
        start_date: effective_admission_date, end_date: overlap_period_end, open_end: OPEN_ENDED_DATE
      ).exists?

      errors.add(effective_admission_date_field, :overlaps_another_hospitalization) if conflict
    end
end
