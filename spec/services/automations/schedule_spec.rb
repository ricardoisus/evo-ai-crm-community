# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Automations::Schedule do
  let(:reminders) { [[120, 'a'], [1800, 'b'], [3600, 'c'], [7200, 'd'], [28_800, 'e']] }
  let(:quiet) { { 'start' => 21, 'end' => 8 } }

  def br(clock, day: 14) = ActiveSupport::TimeZone['America/Sao_Paulo'].parse("2026-12-#{day} #{clock}")

  def due?(index, now:, base:, last: nil)
    described_class.due?(index: index, reminders: reminders, base: base, last_reminder_at: last, now: now, quiet: quiet)
  end

  it 'sends the first one 2 minutes later even at night' do
    base = br('23:30')
    expect(due?(0, base: base, now: br('23:31'))).to be(false)
    expect(due?(0, base: base, now: br('23:32'))).to be(true)
  end

  it 'holds the others until 8h and keeps the intervals between them' do
    base = br('23:00')
    first = br('23:02')
    expect(due?(1, base: base, last: first, now: br('23:30'))).to be(false)
    expect(due?(1, base: base, last: first, now: br('07:59', day: 15))).to be(false)
    second = br('08:00', day: 15)
    expect(due?(1, base: base, last: first, now: second)).to be(true)

    expect(due?(2, base: base, last: second, now: br('08:29', day: 15))).to be(false)
    expect(due?(2, base: base, last: second, now: br('08:30', day: 15))).to be(true)
    expect(due?(3, base: base, last: br('08:30', day: 15), now: br('09:29', day: 15))).to be(false)
    expect(due?(3, base: base, last: br('08:30', day: 15), now: br('09:30', day: 15))).to be(true)
    expect(due?(4, base: base, last: br('09:30', day: 15), now: br('15:29', day: 15))).to be(false)
    expect(due?(4, base: base, last: br('09:30', day: 15), now: br('15:30', day: 15))).to be(true)
  end

  it 'never sends the farewell right after waking up, however late it is' do
    expect(due?(4, base: br('10:00', day: 13), last: br('08:00', day: 15), now: br('08:01', day: 15))).to be(false)
  end

  it 'counts from the last message during the day' do
    base = br('10:00')
    expect(due?(1, base: base, last: br('10:02'), now: br('10:29'))).to be(false)
    expect(due?(1, base: base, last: br('10:02'), now: br('10:30'))).to be(true)
  end

  it 'has nothing beyond the last reminder' do
    expect(due?(5, base: br('10:00'), now: br('12:00', day: 20))).to be(false)
  end
end
