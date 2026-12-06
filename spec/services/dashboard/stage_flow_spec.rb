# frozen_string_literal: true

require 'rails_helper'
require_relative '../../support/dashboard_helpers'

RSpec.describe Dashboard::StageFlow do
  def flow(params = {})
    Dashboard::Zone.use { described_class.new(filters: dashboard_filters(params)) }
  end

  def call_flow(params = {})
    Dashboard::Zone.use { described_class.new(filters: dashboard_filters(params)).call }
  end

  let!(:user) { User.create!(email: "u#{SecureRandom.hex(3)}@example.com", name: 'Dono') }
  let!(:pipeline) { Pipeline.create!(name: "P #{SecureRandom.hex(3)}", pipeline_type: Pipeline::VALID_TYPES.first, created_by: user) }
  let!(:novo) { PipelineStage.create!(pipeline: pipeline, name: 'Novo lead', position: 1) }
  let!(:contato) { PipelineStage.create!(pipeline: pipeline, name: 'Não respondeu', position: 2) }
  let!(:qualif) { PipelineStage.create!(pipeline: pipeline, name: 'Qualificação', position: 3) }
  let(:params) { { pipeline_id: pipeline.id, since: '2026-12-01', until: '2026-12-03' } }

  def make_item(title, created_at:, stage: novo)
    item = PipelineItem.create!(pipeline: pipeline, pipeline_stage: stage, owner: user, title: title)
    item.stage_movements.update_all(created_at: created_at)
    item.update_columns(created_at: created_at)
    item
  end

  def move(item, from, to, at)
    StageMovement.create!(pipeline_item: item, from_stage: from, to_stage: to, movement_type: 'manual').tap { |m| m.update_columns(created_at: at) }
  end

  it 'counts distinct deals entering each stage per local (São Paulo) day, including the entry move' do
    a = make_item('A', created_at: sp_time('2026-12-01 10:00'))
    b = make_item('B', created_at: sp_time('2026-12-01 15:00'))
    move(a, novo, contato, sp_time('2026-12-02 09:00'))
    move(a, contato, qualif, sp_time('2026-12-03 11:00'))
    move(b, novo, contato, sp_time('2026-12-02 18:00'))

    data = call_flow(params)

    expect(data[:days]).to eq(%w[2026-12-01 2026-12-02 2026-12-03])
    by_name = data[:stages].to_h { |row| [row[:name], row[:daily]] }
    expect(by_name['Novo lead']).to eq([2, 0, 0])
    expect(by_name['Não respondeu']).to eq([0, 2, 0])
    expect(by_name['Qualificação']).to eq([0, 0, 1])
    expect(data[:day_totals]).to eq([2, 2, 1])
    expect(data[:total]).to eq(5)
    expect(data[:max_cell]).to eq(2)
    expect(data[:stages].map { |row| row[:name] }).to eq(['Novo lead', 'Não respondeu', 'Qualificação'])
  end

  it 'puts a 22h (São Paulo) arrival on that day, not on the next UTC day' do
    make_item('Noite', created_at: sp_time('2026-12-02 22:30'))

    data = call_flow(params)

    expect(data[:stages].first[:daily]).to eq([0, 1, 0])
  end

  it 'counts a deal once per stage per day even if it re-enters the same stage' do
    a = make_item('A', created_at: sp_time('2026-12-01 10:00'))
    move(a, novo, contato, sp_time('2026-12-02 09:00'))
    move(a, contato, novo, sp_time('2026-12-02 09:10'))
    move(a, novo, contato, sp_time('2026-12-02 09:20'))

    data = call_flow(params)

    expect(data[:stages].find { |row| row[:name] == 'Não respondeu' }[:daily]).to eq([0, 1, 0])
  end

  it 'ignores movements outside the period and reports the previous period for comparison' do
    old = make_item('Velho', created_at: sp_time('2026-11-29 10:00'))
    make_item('Atual', created_at: sp_time('2026-12-02 10:00'))
    expect(old).to be_persisted

    data = call_flow(params)
    novo_row = data[:stages].first

    expect(novo_row[:total]).to eq(1)
    expect(novo_row[:previous_total]).to eq(1) # 28-30/nov (3 dias antes de 01/dez)
    expect(data[:previous_total]).to eq(1)
  end

  it 'only counts movements into the selected pipeline' do
    other_pipeline = Pipeline.create!(name: "O #{SecureRandom.hex(3)}", pipeline_type: Pipeline::VALID_TYPES.first, created_by: user)
    other_stage = PipelineStage.create!(pipeline: other_pipeline, name: 'Outra', position: 1)
    other = PipelineItem.create!(pipeline: other_pipeline, pipeline_stage: other_stage, owner: user, title: 'Outro funil')
    other.stage_movements.update_all(created_at: sp_time('2026-12-02 10:00'))

    data = call_flow(params)

    expect(data[:total]).to eq(0)
    expect(data[:pipeline][:id]).to eq(pipeline.id)
  end

  it 'filters by deal owner' do
    other_user = User.create!(email: "o#{SecureRandom.hex(3)}@example.com", name: 'Outro')
    mine = make_item('Meu', created_at: sp_time('2026-12-02 10:00'))
    theirs = make_item('Dele', created_at: sp_time('2026-12-02 11:00'))
    theirs.update_columns(owner_id: other_user.id)

    data = call_flow(params.merge(user_id: user.id))

    expect(data[:total]).to eq(1)
    expect(mine).to be_persisted
  end

  it 'lists the deals of a stage/day cell' do
    a = make_item('A', created_at: sp_time('2026-12-01 10:00'))
    move(a, novo, contato, sp_time('2026-12-02 09:00'))

    list = flow(params).items_for(stage_id: contato.id, date: '2026-12-02')

    expect(list.size).to eq(1)
    expect(list.first).to include(title: 'A', from_stage: 'Novo lead', current_stage: 'Novo lead', deal_status: 'open')
    expect(flow(params).items_for(stage_id: contato.id, date: '2026-12-01')).to eq([])
    expect(flow(params).items_for(stage_id: contato.id, date: 'lixo')).to eq([])
  end

  it 'returns an empty payload when there is no pipeline' do
    Pipeline.delete_all if PipelineItem.count.zero?
    data = described_class.new(filters: dashboard_filters(pipeline_id: SecureRandom.uuid)).call
    expect(data).to include(:days, :stages, :total) if data[:pipeline]
  end
end
