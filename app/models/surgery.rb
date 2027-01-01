class Surgery < ApplicationRecord
  include Auditable
  include LiveUpdatable
  include ConfigurableRequiredFields
  include TeamAssignable

  # Only the valid DB keys live here -- labels come from
  # config/locales/*.yml (models.surgery.*_options), see Hospitalization for
  # the same pattern.
  SCHEDULING_TYPE_KEYS = %w[elective emergency].freeze
  SURGERY_DATE_STATUS_KEYS = %w[scheduled undecided].freeze
  SLOT_CATEGORY_KEYS = %w[regular simultaneous backup off_slot].freeze
  # Whether a backup (standby) case ended up needing an intervention; asked
  # only for the backup slot category.
  BACKUP_INTERVENTION_KEYS = %w[involved not_involved].freeze

  belongs_to :patient
  # The hospitalization this surgery is part of (same patient), when known.
  belongs_to :hospitalization, optional: true
  # Who performed it when not our own department (blank = our own), e.g. a
  # catheter-lab case done by radiology.
  belongs_to :performing_department, class_name: "Department", optional: true
  # Site vocabulary kept in admin-editable masters (see MasterRecord). All
  # optional: department only means something for simultaneous/backup cases,
  # see clear_fields_the_slot_category_does_not_use.
  belongs_to :department, optional: true
  belongs_to :surgery_location, optional: true
  belongs_to :surgical_device, optional: true
  has_many :surgery_diagnosis_links, dependent: :destroy
  # dependent: :destroy on the through associations: removing one by assignment
  # (patient_diagnosis_ids=) must run the join row's callbacks (audit event,
  # live update); the default deletes the rows without them.
  has_many :patient_diagnoses, through: :surgery_diagnosis_links, dependent: :destroy
  has_many :surgery_procedure_selections, -> { order(:id) }, dependent: :destroy, inverse_of: :surgery
  has_many :selected_surgery_procedures, through: :surgery_procedure_selections, source: :surgery_procedure, dependent: :destroy

  accepts_nested_attributes_for :surgery_procedure_selections,
                                allow_destroy: true,
                                reject_if: ->(attributes) { attributes["surgery_procedure_id"].blank? }

  validates :anesthesia_method, presence: true
  validates :duration_hours, numericality: { greater_than_or_equal_to: 0 }, allow_nil: true
  validates :scheduling_type, presence: true, inclusion: { in: SCHEDULING_TYPE_KEYS }
  validates :slot_category, presence: true, inclusion: { in: SLOT_CATEGORY_KEYS }
  validates :backup_intervention, presence: true, if: :backup_slot?
  validates :backup_intervention, inclusion: { in: BACKUP_INTERVENTION_KEYS }, allow_blank: true
  validate :patient_diagnoses_must_belong_to_patient
  validate :hospitalization_must_belong_to_patient
  validate :hospitalization_must_be_active, if: -> { new_record? || will_save_change_to_hospitalization_id? }
  validate :must_have_at_least_one_procedure_selection
  validate :no_more_than_five_procedure_selections
  validate :no_duplicate_procedure_selections
  validate :valid_surgery_date_status
  validates :slot_number, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :operation_order, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true

  # Emergency surgeries and non-regular slot categories (simultaneous, backup,
  # off_slot) are intentionally unaffected by the slot rules. They do not occupy
  # regular elective slots, so their slot_number is cleared rather than rejected.
  before_validation :clear_slot_number_for_non_regular_slots
  # The form keeps every category's field in the DOM and only hides the ones the
  # selected category does not use, so switching category re-submits the old
  # value. Clear what the new category cannot mean, or a surgery moved back to
  # the regular slots would keep claiming a partner department forever.
  before_validation :clear_fields_the_slot_category_does_not_use
  # Moving an existing surgery to another patient must not leave it pointing at
  # the previous patient's hospitalization.
  before_validation :unlink_hospitalization_of_previous_patient, if: -> { persisted? && patient_id_changed? }
  # A surgery entered for a hospitalization starts out on its team; it can be
  # changed afterwards (and is not kept in step with later team changes).
  before_validation :default_team_from_hospitalization, on: :create

  scope :anesthesia_methods, -> { distinct.order(:anesthesia_method).pluck(:anesthesia_method).compact_blank }
  scope :elective, -> { where(scheduling_type: "elective") }
  scope :emergency, -> { where(scheduling_type: "emergency") }
  scope :undated, -> { where(surgery_date: nil) }
  scope :dated, -> { where.not(surgery_date: nil) }
  # SQL's default null ordering puts NULLs first on an ASC sort, which would
  # otherwise scatter undated surgeries to the front of a "most recent first"
  # list. `surgery_date IS NULL` is 0/false for a dated row and 1/true for an
  # undated one, so ordering by it ascending first always pushes undated rows
  # to the very end regardless of the direction of the date sort that follows.
  scope :ordered_by_surgery_date, -> { order(Arel.sql("surgery_date IS NULL"), surgery_date: :desc, created_at: :desc) }
  # The index reads like a schedule: soonest first, undated at the bottom.
  scope :ascending_by_surgery_date, -> { order(Arel.sql("surgery_date IS NULL"), surgery_date: :asc, created_at: :asc) }

  def self.scheduling_type_options
    SCHEDULING_TYPE_KEYS.index_with { |key| I18n.t("models.surgery.scheduling_type_options.#{key}") }
  end

  def self.surgery_date_status_options
    SURGERY_DATE_STATUS_KEYS.index_with { |key| I18n.t("models.surgery.surgery_date_status_options.#{key}") }
  end

  def self.slot_category_options
    SLOT_CATEGORY_KEYS.index_with { |key| I18n.t("models.surgery.slot_category_options.#{key}") }
  end

  def self.backup_intervention_options
    BACKUP_INTERVENTION_KEYS.index_with { |key| I18n.t("models.surgery.backup_intervention_options.#{key}") }
  end

  def self.backup_intervention_form_options
    backup_intervention_options.map { |k, v| [ v, k ] }
  end

  def self.scheduling_type_form_options
    scheduling_type_options.map { |k, v| [ v, k ] }
  end

  def self.surgery_date_status_form_options
    surgery_date_status_options.map { |k, v| [ v, k ] }
  end

  def self.slot_category_form_options
    slot_category_options.map { |k, v| [ v, k ] }
  end

  def self.filtered(keyword: nil, surgery_procedure_id: nil, anesthesia_method: nil, performed_from: nil, performed_to: nil, scheduling_type: nil, slot_category: nil, undated: nil, include_undated: false)
    scope = all

    if keyword.present?
      scope = scope.joins(:patient).where(
        like_condition("patients.name", "patients.hospital_id", "surgeries.operator_name"),
        pattern: like_pattern(keyword)
      )
    end

    if surgery_procedure_id.present?
      scope = scope.joins(:surgery_procedure_selections)
                   .where(surgery_procedure_selections: { surgery_procedure_id: surgery_procedure_id })
                   .distinct
    end

    scope = scope.where(anesthesia_method: anesthesia_method) if anesthesia_method.present?
    # A NULL surgery_date never satisfies either range comparison, so a
    # date-range search already excludes undated surgeries with no extra code.
    # include_undated keeps undated surgeries visible next to a performed_from
    # bound (the index's default view), where they would otherwise vanish.
    if performed_from.present?
      dated_from = scope.where(surgery_date: performed_from..)
      scope = include_undated ? dated_from.or(scope.undated) : dated_from
    end
    scope = scope.where(surgery_date: ..performed_to) if performed_to.present?
    scope = scope.where(scheduling_type: scheduling_type) if scheduling_type.present?
    scope = scope.where(slot_category: slot_category) if slot_category.present?
    scope = scope.undated if ActiveModel::Type::Boolean.new.cast(undated)
    scope
  end

  def display_procedure_name
    procedure_display_names.presence || "-"
  end

  def procedure_names_display
    procedure_names.join(I18n.t("common.list_separator")).presence || "-"
  end

  def laterality_names_display
    active_surgery_procedure_selections.map(&:laterality_label).join(I18n.t("common.list_separator")).presence || "-"
  end

  def diagnosis_names_display
    patient_diagnoses.map(&:display_name).join(I18n.t("common.list_separator")).presence || "-"
  end

  def procedure_display_names
    active_surgery_procedure_selections.map(&:display_name).join(I18n.t("common.list_separator")).presence
  end

  def procedure_names
    active_surgery_procedure_selections.filter_map(&:procedure_name)
  end

  def active_surgery_procedure_selections
    surgery_procedure_selections.reject(&:marked_for_destruction?)
  end

  def elective?
    scheduling_type == "elective"
  end

  def emergency?
    scheduling_type == "emergency"
  end

  def scheduling_type_label
    self.class.scheduling_type_options[scheduling_type] || scheduling_type
  end

  def regular_slot?
    slot_category == "regular"
  end

  def simultaneous_slot?
    slot_category == "simultaneous"
  end

  def backup_slot?
    slot_category == "backup"
  end

  def off_slot?
    slot_category == "off_slot"
  end

  def slot_category_label
    self.class.slot_category_options[slot_category] || slot_category
  end

  def backup_intervention_label
    self.class.backup_intervention_options[backup_intervention]
  end

  def slot_category_badge_class
    case slot_category
    when "simultaneous" then "badge-info"
    when "backup" then "badge-secondary"
    when "off_slot" then "badge-accent"
    else "badge-ghost"
    end
  end

  # What the calendar, list and PDF show next to a non-regular slot category:
  # the partner department when there is one, otherwise the location.
  def slot_category_detail
    department&.name.presence || surgery_location&.name.presence
  end

  # The hospitalization this surgery is part of, unless it was deleted (a
  # deleted one is hidden from the surgery screens and ledgers).
  def active_hospitalization
    hospitalization unless hospitalization&.deleted?
  end

  # The records whose EditVersion guards the surgery forms: the surgery and
  # the hospitalization whose clinical comment they also write. That is the
  # link stored in the database (a deleted one included), not a submitted one;
  # a new surgery has only the one its form was opened for.
  def versioned_records
    linked_id = persisted? ? hospitalization_id_in_database : hospitalization_id
    [ self, linked_id && Hospitalization.find_by(id: linked_id) ].compact.select(&:persisted?)
  end

  # Own team, else the active hospitalization's (unless the surgery itself was
  # left undecided).
  def effective_team
    team || (team_undecided? ? nil : active_hospitalization&.team)
  end

  def effective_team_undecided?
    effective_team.nil? && (team_undecided? || active_hospitalization&.team_undecided? == true)
  end

  def team_display_date
    surgery_date
  end

  def start_time_display
    start_time&.strftime("%H:%M") || "-"
  end

  def surgery_date_display
    surgery_date ? I18n.l(surgery_date, format: :default) : I18n.t("models.surgery.surgery_date_display_undated")
  end

  # Lets a form explicitly choose between a scheduled surgery_date and
  # "undecided" (see Admission#operation_date_status in alphaledger, the same
  # technique). The default reads back whatever is actually persisted, so any
  # code path that never touches this attribute (dup, seeds, console, an
  # ordinary partial update) sees the value implied by the data rather than
  # being forced through this choice.
  attr_writer :surgery_date_status

  def surgery_date_status
    @surgery_date_status.presence || (persisted? && surgery_date.nil? ? "undecided" : "scheduled")
  end

  def surgery_date_status_specified?
    @surgery_date_status.present?
  end

  def to_s
    "#{surgery_date || I18n.t('models.surgery.to_s_date_not_set')} - #{patient}"
  end

  def duration_minutes
    return nil if duration_hours.blank?

    (duration_hours * 60).round
  end


  def live_update_dates
    hospitalization_ids = live_update_values(:hospitalization_id)
    live_update_values(:surgery_date) +
      live_update_hospitalization_dates(hospitalization_ids, columns: %i[ admission_date scheduled_admission_date scheduled_procedure_date scheduled_surgery_date ])
  end

  def live_update_records
    [ live_update_key("Surgery", id) ] +
      live_update_values(:patient_id).map { |pid| live_update_key("Patient", pid) } +
      live_update_values(:hospitalization_id).map { |hid| live_update_key("Hospitalization", hid) }
  end

  private

  def clear_slot_number_for_non_regular_slots
    self.slot_number = nil if emergency? || !regular_slot?
  end

  # department only means anything for the two categories that run in
  # another department's slot. The location, by contrast, is deliberately kept for
  # the regular slots too (a regular case can still record which room it ran
  # in); it is only meaningless when the case sits in a partner department's
  # slot rather than a room of our own.
  def clear_fields_the_slot_category_does_not_use
    self.department = nil unless simultaneous_slot? || backup_slot?
    self.surgery_location = nil if simultaneous_slot? || backup_slot?
    self.backup_intervention = nil unless backup_slot?
  end

  def default_team_from_hospitalization
    return if team || team_undecided? || hospitalization.nil?

    self.team = hospitalization.team
    self.team_undecided = hospitalization.team_undecided?
  end

  def unlink_hospitalization_of_previous_patient
    self.hospitalization = nil if hospitalization && hospitalization.patient_id != patient_id
  end

  def hospitalization_must_belong_to_patient
    return if hospitalization.nil? || patient_id.blank?
    return if hospitalization.patient_id == patient_id

    errors.add(:hospitalization, :must_belong_to_selected_patient)
  end

  def hospitalization_must_be_active
    return if hospitalization.nil? || !hospitalization.deleted?

    errors.add(:hospitalization, :must_be_active)
  end

  def patient_diagnoses_must_belong_to_patient
    return if patient_diagnoses.empty? || patient_id.blank?
    return if patient_diagnoses.all? { |pd| pd.patient_id == patient_id }

    errors.add(:patient_diagnoses, :must_all_belong_to_selected_patient)
  end

  def must_have_at_least_one_procedure_selection
    return if procedure_names.any?

    errors.add(:surgery_procedure_selections, :must_include_at_least_one_procedure)
  end

  def no_more_than_five_procedure_selections
    return if procedure_names.size <= 5

    errors.add(:surgery_procedure_selections, :too_many_procedure_selections)
  end

  def no_duplicate_procedure_selections
    return if procedure_names.uniq.size == procedure_names.size

    errors.add(:surgery_procedure_selections, :no_duplicate_procedure_selections)
  end

  # Only checked when surgery_date_status is explicitly assigned (i.e. the
  # form submitted it), so dup/seeds/console/plain attribute updates that
  # never set it are unaffected. Never silently clears surgery_date itself --
  # a contradiction is surfaced as an error for the user to resolve.
  def valid_surgery_date_status
    return unless surgery_date_status_specified?

    unless SURGERY_DATE_STATUS_KEYS.include?(@surgery_date_status)
      errors.add(:surgery_date_status, :not_valid)
      return
    end

    raw = surgery_date_before_type_cast
    if @surgery_date_status == "undecided"
      errors.add(:surgery_date, :must_be_blank_when_undecided) if raw.present?
    elsif raw.blank?
      errors.add(:surgery_date, :must_be_entered_or_undecided)
    end
  end
end
