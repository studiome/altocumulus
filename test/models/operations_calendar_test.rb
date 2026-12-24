require "test_helper"

class OperationsCalendarTest < ActiveSupport::TestCase
  test "defaults to a 50-day range starting 7 days ago" do
    calendar = OperationsCalendar.build

    assert_equal Date.current - 7, calendar.start_date
    assert_equal 50, calendar.days
    assert_equal 50, calendar.dates.size
    assert_equal Date.current - 7, calendar.dates.first
    assert_equal Date.current + 42, calendar.dates.last
  end

  test "default_range spans the default calendar" do
    range = OperationsCalendar.default_range

    assert_equal Date.current - 7, range.first
    assert_equal Date.current + 42, range.last
  end

  test "honors an explicit start and days" do
    calendar = OperationsCalendar.build(start: "2026-01-01", days: 10)

    assert_equal Date.new(2026, 1, 1), calendar.start_date
    assert_equal 10, calendar.dates.size
    assert_equal Date.new(2026, 1, 10), calendar.dates.last
  end

  test "raises InvalidRangeError for an unparsable start date instead of raising Date::Error" do
    assert_raises(OperationsCalendar::InvalidRangeError) do
      OperationsCalendar.build(start: "not-a-date")
    end
  end

  test "raises InvalidRangeError for a non-numeric days value" do
    assert_raises(OperationsCalendar::InvalidRangeError) do
      OperationsCalendar.build(days: "abc")
    end
  end

  test "raises InvalidRangeError for a days value beyond MAX_DAYS" do
    assert_raises(OperationsCalendar::InvalidRangeError) do
      OperationsCalendar.build(days: OperationsCalendar::MAX_DAYS + 1)
    end
  end

  test "raises InvalidRangeError for a zero or negative days value" do
    assert_raises(OperationsCalendar::InvalidRangeError) do
      OperationsCalendar.build(days: 0)
    end
  end

  test "raises InvalidRangeError for a non-numeric days array param rather than erroring" do
    assert_raises(OperationsCalendar::InvalidRangeError) do
      OperationsCalendar.build(days: [ "10" ])
    end
  end

  test "admission_count_for excludes discarded hospitalizations" do
    date = admission_free_date
    create_hospitalization(scheduled_admission_date: date)
    deleted = create_hospitalization(scheduled_admission_date: date)
    deleted.discard!

    calendar = OperationsCalendar.build(start: date - 1, days: 3)

    assert_equal 1, calendar.admission_count_for(date)
  end

  # The whole app treats effective_admission_date (actual if present,
  # otherwise scheduled) as the single canonical date of a hospitalization --
  # sorting, Hospitalization.filtered's date-range filter, and the overlap
  # validation all key off it. The calendar's admission count must follow the
  # same rule: one hospitalization contributes to exactly one day's count,
  # never two, even when the scheduled and actual dates differ.
  test "admission_count_for counts a hospitalization once, at its effective (actual) date, not its superseded scheduled date" do
    scheduled_date = admission_free_date(span: 2)
    actual_date = scheduled_date + 1
    create_hospitalization(scheduled_admission_date: scheduled_date, admission_date: actual_date)

    calendar = OperationsCalendar.build(start: scheduled_date - 1, days: 5)

    assert_equal 0, calendar.admission_count_for(scheduled_date)
    assert_equal 1, calendar.admission_count_for(actual_date)
  end

  # This is the regression case: admitting a patient on exactly the day that
  # was scheduled (the ordinary, common case) must still count as one
  # admission for that day, not two.
  test "admission_count_for counts a hospitalization once when the actual admission date matches the scheduled date" do
    date = admission_free_date
    create_hospitalization(scheduled_admission_date: date, admission_date: date)

    calendar = OperationsCalendar.build(start: date - 1, days: 3)

    assert_equal 1, calendar.admission_count_for(date)
  end

  test "admission_warning? is driven by the configured threshold" do
    date = admission_free_date
    3.times { create_hospitalization(scheduled_admission_date: date) }

    default_calendar = OperationsCalendar.build(start: date - 1, days: 3)
    assert_not default_calendar.admission_warning?(date)

    with_admission_warning_threshold(2) do
      calendar = OperationsCalendar.build(start: date - 1, days: 3)
      assert calendar.admission_warning?(date)
    end
  end

  test "exceeding the admission threshold does not block saving a hospitalization for that date" do
    date = admission_free_date

    with_admission_warning_threshold(1) do
      create_hospitalization(scheduled_admission_date: date)
      second = Hospitalization.new(
        patient: new_patient, scheduled_admission_date: date, reason: "r2",
        hospitalization_diagnoses_attributes: [ { diagnosis_id: diagnoses(:appendicitis).id } ]
      )

      assert second.save, second.errors.full_messages.to_sentence

      calendar = OperationsCalendar.build(start: date - 1, days: 3)
      assert calendar.admission_warning?(date)
    end
  end

  test "a comment-only day does not stop elective slots and exposes its note" do
    tuesday = next_wday(2)
    Holiday.create!(date: tuesday, holiday: false, note: "Fire drill today")

    calendar = OperationsCalendar.build(start: tuesday, days: 1)
    usage = calendar.slot_usages[tuesday]

    assert usage.configured?
    assert_not usage.holiday?
    assert_equal "Fire drill today", usage.holiday.note
  end

  test "a closed holiday stops elective slots" do
    tuesday = next_wday(2)
    Holiday.create!(date: tuesday, holiday: true, name: "Special Closure")

    calendar = OperationsCalendar.build(start: tuesday, days: 1)
    usage = calendar.slot_usages[tuesday]

    assert_not usage.configured?
    assert usage.holiday?
  end

  test "admission_count_for excludes a soft-deleted hospitalization even though its date is in the future" do
    date = admission_free_date(from: Date.current + 10)
    deleted = create_hospitalization(scheduled_admission_date: date)
    deleted.discard!

    calendar = OperationsCalendar.build
    assert_equal 0, calendar.admission_count_for(date)
  end

  test "issues a fixed number of queries regardless of the number of days" do
    small_count = count_queries { OperationsCalendar.build(days: 10) }
    large_count = count_queries { OperationsCalendar.build(days: 100) }

    assert_equal small_count, large_count
  end

  test "referred_from_for returns the referral source of the hospitalization covering the surgery date" do
    date = admission_free_date
    patient = new_patient
    create_hospitalization(patient: patient, scheduled_admission_date: date - 1, discharge_date: date + 3,
                           outcome: "recovered", referred_from: "City Clinic")
    surgery = create_surgery(patient, date)

    calendar = OperationsCalendar.build(start: date - 1, days: 3)

    assert_equal "City Clinic", calendar.referred_from_for(surgery)
  end

  test "referred_from_for also matches a hospitalization by its scheduled surgery date" do
    date = admission_free_date(span: 10)
    patient = new_patient
    create_hospitalization(patient: patient, scheduled_admission_date: date - 5, scheduled_surgery_date: date,
                           admission_date: date + 1, referred_from: "Moved Clinic")
    surgery = create_surgery(patient, date)

    calendar = OperationsCalendar.build(start: date - 1, days: 3)

    assert_equal "Moved Clinic", calendar.referred_from_for(surgery)
  end

  test "referred_from_for ignores hospitalizations that do not cover the date, are discarded or have no referral" do
    date = admission_free_date(span: 30)
    outside = new_patient
    create_hospitalization(patient: outside, scheduled_admission_date: date + 10, referred_from: "Later Clinic")
    discarded = new_patient
    create_hospitalization(patient: discarded, scheduled_admission_date: date - 1, referred_from: "Gone").discard!
    blank = new_patient
    create_hospitalization(patient: blank, scheduled_admission_date: date - 1)

    surgeries = [ outside, discarded, blank ].map { |patient| create_surgery(patient, date) }
    calendar = OperationsCalendar.build(start: date - 1, days: 3)

    surgeries.each { |surgery| assert_nil calendar.referred_from_for(surgery) }
  end

  test "referred_from_for adds no queries per surgery" do
    date = admission_free_date(span: 3)
    create_surgery(new_patient, date)
    one = count_queries { OperationsCalendar.build(start: date, days: 2) }
    3.times { create_surgery(new_patient, date) }
    many = count_queries { OperationsCalendar.build(start: date, days: 2) }

    assert_equal one, many
  end

  test "the warning compares the day with its own threshold" do
    monday = next_wday(1) + 14
    monday += 7 while Hospitalization.admitted_between(monday, monday + 1).exists?
    3.times { create_hospitalization(scheduled_admission_date: monday) }
    3.times { create_hospitalization(scheduled_admission_date: monday + 1) }
    AdmissionThresholdRule.create!(day_of_week: monday.wday, threshold: 2)
    board = OperationsCalendar.build(start: monday.iso8601, days: 2)

    assert_equal 2, board.admission_threshold_for(monday)
    assert board.admission_warning?(monday)
    assert_not board.admission_warning?(monday + 1), "Tuesday uses the default"
    assert_not board.admission_threshold_overridden?(monday)
  end

  test "a per-date override wins and is marked" do
    monday = next_wday(1) + 14
    monday += 7 while Hospitalization.admitted_between(monday, monday + 1).exists?
    3.times { create_hospitalization(scheduled_admission_date: monday) }
    AdmissionThresholdRule.create!(day_of_week: monday.wday, threshold: 2)
    Holiday.create!(date: monday, holiday: false, admission_threshold: 10)
    board = OperationsCalendar.build(start: monday.iso8601, days: 2)

    assert_equal 10, board.admission_threshold_for(monday)
    assert board.admission_threshold_overridden?(monday)
    assert_not board.admission_warning?(monday)
  end

  private

    # A fresh, hospitalization-free patient, so a new reservation can never
    # collide with the no-overlapping-period validation against fixture data
    # (patients(:one) carries an open-ended fixture hospitalization that
    # would conflict with almost any future date).
    def new_patient
      @patient_sequence = (@patient_sequence || 0) + 1
      Patient.create!(
        name: "Calendar Test Patient #{@patient_sequence}", hospital_id: "CAL#{@patient_sequence}",
        date_of_birth: Date.new(1980, 1, 1)
      )
    end

    def create_surgery(patient, date)
      Surgery.create!(
        patient: patient, surgery_date: date, anesthesia_method: "General",
        surgery_procedure_selections_attributes: [ { surgery_procedure_id: surgery_procedures(:appendectomy).id } ]
      )
    end

    def create_hospitalization(**attrs)
      Hospitalization.create!(
        {
          patient: new_patient, reason: "Calendar test reservation",
          hospitalization_diagnoses_attributes: [ { diagnosis_id: diagnoses(:appendicitis).id } ]
        }.merge(attrs)
      )
    end

    def with_admission_warning_threshold(value)
      original = Rails.application.config.x.admission_warning_threshold
      Rails.application.config.x.admission_warning_threshold = value
      yield
    ensure
      Rails.application.config.x.admission_warning_threshold = original
    end

    # The first future date (on/after `from`) starting a run of `span` days on
    # which no fixture hospitalization is admitted. Fixtures carry hard-coded
    # dates, so a plain `Date.current + n` eventually lands on one of them
    # (e.g. hospitalizations(:four) on 2026-10-01) and skews the counts.
    def admission_free_date(from: Date.current + 5, span: 1)
      date = from
      date += 1 while Hospitalization.admitted_between(date, date + span - 1).exists?
      date
    end

    # The first date on/after Date.current that falls on the given wday
    # (0 = Sunday), so tests don't depend on which real-world day they run on.
    def next_wday(wday)
      date = Date.current + (wday - Date.current.wday) % 7
      # The fixtures hold fixed-date holidays that the real "next" day can hit.
      date += 7 while Holiday.exists?(date: date)
      date
    end

    # Query-cache-disabled so that two sequential builds in the same test are
    # counted independently: without this, a second call's parameter-free
    # queries (the summary scopes, which are byte-identical SQL both times)
    # would come back as cache hits and silently under-count.
    def count_queries
      count = 0
      counter = ->(_name, _started, _finished, _unique_id, payload) do
        count += 1 unless payload[:cached] || payload[:name] == "SCHEMA"
      end

      ActiveRecord::Base.lease_connection.materialize_transactions
      ActiveRecord::Base.uncached do
        ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      end
      count
    end
end
