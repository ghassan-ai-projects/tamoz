# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Minitest/MultipleAssertions

require_relative 'test_helper'
require_relative 'support/autonomy_case'
require_relative 'support/work_loop_fixtures'

# Plumbing only: what a supervisor reads to tell a drained or a hung runtime, and the backup verb.
class AgentCLIOperationsTest < Minitest::Test
  include AutonomyCase

  def test_status_is_drained_only_when_nothing_is_left
    with_runtime do |rt|
      rt.cli(%w[status --json])
      document = JSON.parse(rt.out)

      assert_equal 'tamoz.status.v1', document.fetch('schema')
      assert document.fetch('drained')

      rt.cli(%w[queue add --task Read --profile trusted --thread t-1 --json])

      assert_equal 'tamoz.queue_add.v1', JSON.parse(rt.out).fetch('schema')
      rt.cli(%w[status --json])

      refute JSON.parse(rt.out).fetch('drained')
    end
  end

  def test_backup_writes_a_copy_once_and_refuses_a_bad_timeout
    with_runtime do |rt|
      destination = File.join(rt.dir, 'copy.sqlite3')

      assert_equal 0, rt.cli(%W[backup #{destination} --timeout 30 --json]), rt.err
      document = JSON.parse(rt.out)

      assert_equal 'tamoz.backup.v1', document.fetch('schema')
      assert_equal File.size(destination), document.fetch('bytes')
      refute_equal 0, rt.cli(%W[backup #{destination}])
      assert_match(/already exists/, rt.err)
      refute_equal 0, rt.cli(%W[backup #{destination}.2 --timeout 0])
      assert_match(/positive/, rt.err)
    end
  end

  def test_an_idle_worker_beats_once_per_sleep
    events = Queue.new
    runtime = Struct.new(:path) { def close_approval_session = nil }.new('/runtime')
    worker = Tamoz::Agent::Worker.new(runtime:, session_builder: lambda { |_thread|
    }, poll_interval: 0.01, heartbeat_interval: 0,
                                      emitter: ->(event) { events << event })
    worker.define_singleton_method(:poll_once) { false }
    thread = Thread.new { worker.run }
    seen = []
    seen << events.pop until seen.count { |event| event.fetch('event') == 'worker.heartbeat' } == 2
    worker.stop!('test')
    thread.join

    assert(seen.all? { |event| event.fetch('schema') == 'tamoz.worker_event.v1' })
    assert_equal 0, seen.find { |event| event.fetch('event') == 'worker.heartbeat' }.fetch('processed')
  end
end

# rubocop:enable Metrics/AbcSize, Minitest/MultipleAssertions
