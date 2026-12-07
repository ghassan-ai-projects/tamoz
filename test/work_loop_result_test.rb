# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Minitest/MultipleAssertions

require_relative 'test_helper'
require_relative 'support/work_loop_fixtures'
require_relative 'support/probe_fixture'

# A read-only work turn ending with an operator-declared result. Scripted model: plumbing only.
class WorkLoopResultTest < Minitest::Test
  include WorkLoopFixtures

  SCHEMA = {
    'type' => 'object', 'additionalProperties' => false, 'required' => %w[title rows],
    'properties' => { 'title' => { 'type' => 'string' },
                      'rows' => { 'type' => 'array', 'maxItems' => 3,
                                  'items' => { 'type' => 'object', 'required' => ['label'],
                                               'properties' => { 'label' => { 'type' => 'string' },
                                                                 'level' => { 'type' => 'string',
                                                                              'enum' => %w[ok low] } } } } }
  }.freeze
  VIEW = { 'title' => 'Ponds', 'rows' => [{ 'label' => 'pond-07', 'level' => 'low' }] }.freeze

  def kind = Tamoz::Harness::ResultKind.new(name: 'view', description: 'Return a view of the ponds.', schema: SCHEMA)

  def run_turn(turns)
    with_work_workspace do |root, adapter|
      probes, = ProbeFixture.source(['02:10 aerator-2 tripped'])
      model = ScriptedConversationModel.new(turns:)
      session = Tamoz::Agent::Session.new(
        model:, toolbox: Tamoz::Agent::Toolbox.new(root:, allow_changes: false), checkpointer: adapter,
        routing: :work, approval_engine: Tamoz::Agent.build_approval_engine(profile_name: 'plan'),
        approval_session_id: 'result-test', artifact_store: adapter.bind_artifact_store(tenant: 'result-test'),
        artifact_tenant: 'result-test', mcp: probes, harness: { result: kind }
      )
      yield session.start('Show the ponds.', thread: 'result', request_id: 'result-1'), model
    end
  end

  def returned(view) = ['return_view', { 'summary' => 'Pond 7 is low.', 'view' => view }]

  def test_a_valid_view_ends_the_turn_and_is_stored_with_its_schema_digest
    run_turn([{ calls: [returned(VIEW)] }]) do |outcome, model|
      verification = outcome.state.fetch(:verification)

      assert_includes JSON.parse(model.requests.first).fetch('tools').map { |tool| tool.dig('function', 'name') },
                      'return_view'
      assert_equal 'returned_result', outcome.state.fetch(:terminal_reason)
      assert_equal 'Pond 7 is low.', verification.fetch('answer')
      assert_equal({ 'kind' => 'view', 'document' => VIEW, 'schema_digest' => kind.schema_digest },
                   verification.fetch('result'))
    end
  end

  def test_a_view_that_breaks_the_schema_goes_back_to_the_model_and_is_never_stored
    bad = { 'title' => 'Ponds', 'rows' => [{ 'label' => 'pond-07', 'level' => 'empty' }] }
    run_turn([{ calls: [returned(bad)] }, { calls: [returned(VIEW)] }]) do |outcome, model|
      assert_match(/Result not accepted: view does not match its schema/, model.requests[1])
      assert_equal VIEW, outcome.state.fetch(:verification).fetch('result').fetch('document')
    end
  end

  def test_a_schema_outside_the_subset_is_refused
    [{ 'type' => 'array' }, SCHEMA.merge('oneOf' => []), SCHEMA.merge('additionalProperties' => true),
     SCHEMA.merge('properties' => { 'x' => { 'type' => 'string', 'pattern' => 'a' } }),
     SCHEMA.merge('properties' => { 'x' => { 'type' => 'null' } })].each do |schema|
      assert_raises(Tamoz::Harness::Error, schema.inspect) do
        Tamoz::Harness::ResultKind.new(name: 'view', description: 'd', schema:)
      end
    end
    assert_raises(Tamoz::Harness::Error) { Tamoz::Harness::ResultKind.new(name: 'View!', description: 'd', schema: SCHEMA) }
  end
end
# rubocop:enable Metrics/AbcSize, Minitest/MultipleAssertions
