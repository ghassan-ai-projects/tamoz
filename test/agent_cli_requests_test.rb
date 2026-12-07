# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Minitest/MultipleAssertions

require_relative 'test_helper'
require_relative 'support/autonomy_case'
require_relative 'support/work_loop_fixtures'

# Plumbing only: a scripted provider proves another program can follow a request through the CLI.
class AgentCLIRequestsTest < Minitest::Test
  include AutonomyCase

  def test_a_caller_request_id_is_idempotent_and_needs_a_thread
    with_runtime do |rt|
      add = %w[queue add --task Read --profile trusted --thread t-1 --request-id r-1 --json]

      assert_equal 0, rt.cli(add)
      assert_equal 'r-1', JSON.parse(rt.out).fetch('request_id')
      assert_equal 0, rt.cli(add)
      refute_equal 0, rt.cli(%w[queue add --task Other --profile trusted --thread t-1 --request-id r-1])
      refute_equal 0, rt.cli(%w[queue add --task Read --profile trusted --request-id r-2])
      rt.cli(%w[queue changes --json])

      assert_equal([%w[r-1 queued]], JSON.parse(rt.out).fetch('changes').map do |c|
        c.values_at('request_id', 'status')
      end)
    end
  end

  def test_result_reads_the_answer_usage_and_digest_of_one_request
    with_runtime do |rt|
      factory = answering_factory('The note says hello.')
      rt.cli(%w[queue add --task Read --profile trusted --thread t-1 --request-id r-1])
      rt.cli(%w[result t-1 --request r-1 --json])

      assert_equal 'queued', JSON.parse(rt.out).fetch('state')

      rt.cli(%w[--work-routing worker --once --json], factory:)

      assert_equal 0, rt.cli(%w[result t-1 --request r-1 --json])
      document = JSON.parse(rt.out)

      assert_equal 'tamoz.request_result.v1', document.fetch('schema')
      assert_equal %w[ended answered], document.values_at('state', 'reason')
      assert_equal 'The note says hello.', document.fetch('answer')
      assert_equal 1, document.dig('usage', 'model_calls')
      body = document.except('schema', 'digest')

      assert_equal Tamoz::Core.digest("tamoz.request_result.v1\n", body), document.fetch('digest')
      refute_equal 0, rt.cli(%w[result t-1 --request missing --json])
    end
  end

  def test_the_change_feed_returns_each_change_once_in_order
    with_runtime do |rt|
      rt.cli(%w[queue add --task Read --profile trusted --thread t-1 --request-id r-1])
      rt.cli(%w[--work-routing worker --once --json], factory: answering_factory('done'))
      rt.cli(%w[queue changes --after 0 --limit 2 --json])
      first = JSON.parse(rt.out)
      rt.cli(%W[queue changes --after #{first.fetch('next')} --json])
      rest = JSON.parse(rt.out)

      statuses = (first.fetch('changes') + rest.fetch('changes')).map { |change| change.fetch('status') }

      assert_equal 'queued', statuses.first
      assert_equal 'completed', statuses.last
      rt.cli(%W[queue changes --after #{rest.fetch('next')} --json])

      assert_empty JSON.parse(rt.out).fetch('changes')
    end
  end

  def test_a_cancelled_queued_request_stops_as_cancelled_by_the_user_without_a_channel
    with_runtime do |rt|
      rt.cli(%w[queue add --task Read --profile trusted --thread t-1 --request-id r-1])

      assert_equal 0, rt.cli(%w[queue cancel t-1 --request r-1 --json])
      assert_equal 'requested', JSON.parse(rt.out).fetch('status')
      refute_equal 0, rt.cli(%w[queue cancel t-1 --request r-1])

      rt.cli(%w[--work-routing worker --once --json], factory: answering_factory('must not run'))
      rt.cli(%w[result t-1 --request r-1 --json])
      document = JSON.parse(rt.out)

      assert_equal %w[ended cancelled_by_user], document.values_at('state', 'reason')
      refute_equal 'must not run', document['answer']
      refute_equal 0, rt.cli(%w[queue cancel t-1 --request r-1])
    end
  end

  def test_a_request_paused_for_approval_is_followed_to_its_outcome_and_cannot_be_cancelled
    with_runtime(approval_profile: 'review') do |runtime|
      File.write(File.join(runtime.workspace, 'note.txt'), "hello\n")
      runtime.cli(['queue', 'add', '--task', 'Fix note.txt', '--profile', 'trusted', '--thread', 't-1',
                   '--request-id', 'r-1'],
                  factory: edit_factory)
      runtime.cli(%w[worker --once --json], factory: edit_factory)
      runtime.cli(%w[result t-1 --request r-1 --json])

      assert_equal 'paused', JSON.parse(runtime.out).fetch('state')

      refute_equal 0, runtime.cli(%w[queue cancel t-1 --request r-1])
      assert_match(/approve --deny/, runtime.err)
      runtime.cli(%W[approve #{runtime.pending_approvals.first.fetch('request_id')} --json])
      runtime.cli(%w[worker --once --json], factory: edit_factory)
      runtime.cli(%w[result t-1 --request r-1 --json])

      assert_equal 'ended', JSON.parse(runtime.out).fetch('state')
      refute_equal 0, runtime.cli(%w[queue cancel t-1 --request r-1])
    end
  end

  private

  def answering_factory(answer)
    model = WorkLoopFixtures::ScriptedConversationModel.new(turns: [{ content: answer }])
    ->(_options) { model }
  end
end

# rubocop:enable Metrics/AbcSize, Minitest/MultipleAssertions
