# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Minitest/MultipleAssertions

require_relative 'test_helper'

class SQLiteRequestChangesTest < Minitest::Test
  def test_every_request_transition_appends_one_change_in_order
    with_app do |_adapter, app|
      app.durable_runner.deliver({ 'amount' => 1 }, thread: 't-1', request_id: 'r-1')
      app.durable_runner.deliver({ 'amount' => 2 }, thread: 't-2', request_id: 'r-2')

      changes = app.checkpointer.request_changes(after: 0, limit: 100)
      by_request = changes.group_by { |change| change.fetch(:request_id) }

      assert_equal %w[r-1 r-2], changes.map { |change| change.fetch(:request_id) }.uniq
      by_request.each_value do |entries|
        assert_equal :queued, entries.first.fetch(:to_status)
        assert_equal :completed, entries.last.fetch(:to_status)
        assert_operator entries.length, :>, 2
      end
      ids = changes.map { |change| change.fetch(:change_id) }

      assert_equal ids.sort, ids
      assert_equal changes.drop(2), app.checkpointer.request_changes(after: ids[1], limit: 100)
      assert_empty app.checkpointer.request_changes(after: ids.last, limit: 100)
    end
  end

  def test_change_ids_never_repeat_after_a_thread_purge
    with_app(limits: Tamoz::SQLite::Limits.new(deletion_retention: 0)) do |adapter, app|
      app.durable_runner.deliver({ 'amount' => 1 }, thread: 'gone', request_id: 'r-1')
      before = app.checkpointer.request_changes(after: 0, limit: 100)
      purge(adapter, app, 'gone')
      app.durable_runner.deliver({ 'amount' => 1 }, thread: 'next', request_id: 'r-2')

      after = app.checkpointer.request_changes(after: before.last.fetch(:change_id), limit: 100)

      refute_empty after
      assert_equal before, app.checkpointer.request_changes(after: 0, limit: before.length)
      assert(after.all? { |change| change.fetch(:thread_id) == 'next' })
    end
  end

  def test_a_cancel_stamps_its_target_once_and_queues_the_cancel_request
    with_app do |_adapter, app|
      app.durable_runner.submit({ 'amount' => 1 }, thread: 't-1', request_id: 'r-1')
      store = app.checkpointer

      refute store.cancellation_requested?(thread_id: 't-1', request_id: 'r-1')

      cancel = lambda do |id|
        store.request_cancellation(thread_id: 't-1', request_id: id, target_request_id: 'r-1',
                                   payload: { 'task' => { 'cancel' => true } }, now: Time.now)
      end

      assert_equal :requested, cancel.call('c-1')
      assert store.cancellation_requested?(thread_id: 't-1', request_id: 'r-1')
      assert_equal :redirect, store.fetch_request(thread_id: 't-1', request_id: 'c-1').operation
      assert_raises(Tamoz::CheckpointConflictError) { cancel.call('c-2') }
      assert_nil store.fetch_request(thread_id: 't-1', request_id: 'c-2')
      assert_raises(Tamoz::CheckpointConflictError) do
        store.request_cancellation(thread_id: 't-1', request_id: 'c-3', target_request_id: 'missing',
                                   payload: { 'task' => { 'cancel' => true } }, now: Time.now)
      end
    end
  end

  def test_the_observed_stamp_is_written_once
    with_app do |adapter, app|
      app.durable_runner.submit({ 'amount' => 1 }, thread: 't-1', request_id: 'r-1')
      store = app.checkpointer
      store.request_cancellation(thread_id: 't-1', request_id: 'c-1', target_request_id: 'r-1',
                                 payload: { 'task' => { 'cancel' => true } }, now: Time.at(10))
      store.mark_cancellation_observed(thread_id: 't-1', now: Time.at(20))
      store.mark_cancellation_observed(thread_id: 't-1', now: Time.at(30))

      database = SQLite3::Database.new(adapter.path)
      observed = database.get_first_value(
        "SELECT cancellation_observed_at_ms FROM tamoz_requests WHERE request_id = 'r-1'"
      )
      database.close

      assert_equal 20_000, observed
    end
  end

  private

  def with_app(limits: Tamoz::SQLite::Limits.new)
    Dir.mktmpdir('tamoz-changes') do |directory|
      adapter = Tamoz::SQLite::Adapter.new(path: File.join(directory, 'tamoz.sqlite3'), limits:)
      yield adapter, definition.compile(checkpointer: adapter)
    ensure
      adapter&.close
    end
  end

  def purge(adapter, app, thread)
    authorization = Tamoz::SQLite::DeletionAuthorization.new(actor: 'test.operator', reason: 'test cleanup')
    report = adapter.tombstone_thread(thread_id: thread, expected_tips: { [] => app.state(thread:).checkpoint_id },
                                      authorization:)
    adapter.purge_thread(tombstone_id: report.tombstone_id)
  end

  def definition
    Tamoz.graph(name: 'request-changes', version: '1') do
      state :amount, default: 0
      node(:finish, implementation_name: 'request-changes.finish', version: '1') do |state, _c|
        { amount: state[:amount] }
      end
      edge Tamoz::START, :finish
      edge :finish, Tamoz::END
    end
  end
end

# rubocop:enable Metrics/AbcSize, Minitest/MultipleAssertions
