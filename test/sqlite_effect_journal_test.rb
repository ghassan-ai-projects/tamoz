# frozen_string_literal: true

require_relative "test_helper"
require_relative 'support/effect_attempt_fixture'

class SQLiteEffectJournalTest < Minitest::Test
  include EffectAttemptFixture

  def test_prepare_start_complete_is_idempotent_and_succeeded_is_immutable
    with_effect_store do |_adapter, app, store, execution_id|
      completed = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.effect",
        ttl: store.writer_ttl
      ) do |writer|
        decision = prepare_effect(
          writer.effects,
          execution_id:,
          safety: :idempotent
        )
        assert_equal :execute, decision.action
        refute_nil decision.attempt_token
        running = writer.effects.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
        assert_equal :running, running.status

        completed = writer.effects.complete(
          key: decision.record.key,
          attempt_token: decision.attempt_token,
          status: :succeeded,
          result: {"receipt" => "ok"},
          external_id: "external.1"
        )
        assert_equal :succeeded, completed.status
        duplicate = writer.effects.complete(
          key: decision.record.key,
          attempt_token: decision.attempt_token,
          status: :succeeded,
          result: {"receipt" => "ok"},
          external_id: "external.1"
        )
        assert_equal completed, duplicate
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.replay",
        ttl: store.writer_ttl
      ) do |writer|
        replay = prepare_effect(
          writer.effects,
          execution_id:,
          safety: :idempotent
        )
        assert_equal :return, replay.action
        assert_nil replay.attempt_token
        assert_equal(
          {"receipt" => "ok"},
          replay.record.attempts.last.result
        )
        assert_raises(Tamoz::CheckpointConflictError) do
          writer.effects.complete(
            key: replay.record.key,
            attempt_token: completed.attempts.last.attempt_token,
            status: :succeeded,
            result: {"receipt" => "different"},
            external_id: "external.1"
          )
        end
      end
      assert_equal :completed, app.state(thread: "thread.effects").status
    end
  end

  def test_effect_census_preserves_request_association_separately_from_effect_identity
    with_effect_store do |_adapter, _app, store, execution_id|
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.association",
        ttl: store.writer_ttl
      ) do |writer|
        first = prepare_effect(
          writer.effects, execution_id:, task_id: "task.first", request_id: "request.first",
                          safety: :idempotent
        )
        second = prepare_effect(
          writer.effects, execution_id:, task_id: "task.second", request_id: "request.second",
                          safety: :idempotent
        )

        census = store.effect_census
        assert_equal "request.first", census.find { |row| row[:effect_key] == first.record.key }[:request_id]
        assert_equal "request.second", census.find { |row| row[:effect_key] == second.record.key }[:request_id]
      end
    end
  end

  # Canonicality is a byte property. SQLite hands BLOB columns back as
  # ASCII-8BIT while the state codec dumps UTF-8, so an encoding-sensitive
  # `==` forged a CheckpointCorruptionError for any receipt that was not
  # ASCII-only — every real model reply containing an em dash, a curly quote,
  # or an accent crashed the durable session on replay.
  def test_non_ascii_effect_receipt_replays_without_forging_corruption
    receipt = {"reply" => "résumé — “quoted” ✅"}
    with_effect_store do |_adapter, _app, store, execution_id|
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.effect",
        ttl: store.writer_ttl
      ) do |writer|
        decision = prepare_effect(
          writer.effects,
          execution_id:,
          safety: :idempotent
        )
        writer.effects.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
        completed = writer.effects.complete(
          key: decision.record.key,
          attempt_token: decision.attempt_token,
          status: :succeeded,
          result: receipt,
          external_id: "external.utf8"
        )
        assert_equal receipt, completed.attempts.last.result
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.replay",
        ttl: store.writer_ttl
      ) do |writer|
        replay = prepare_effect(
          writer.effects,
          execution_id:,
          safety: :idempotent
        )
        assert_equal :return, replay.action
        assert_equal receipt, replay.record.attempts.last.result
      end
    end
  end

  def test_effect_census_keeps_the_newest_effects_when_the_limit_cuts_and_lists_them_oldest_first
    with_effect_store do |adapter, _app, store, execution_id|
      keys = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.census",
        ttl: store.writer_ttl
      ) do |writer|
        keys = %w[task.oldest task.middle task.newest].map do |task_id|
          prepare_effect(writer.effects, execution_id:, task_id:, safety: :idempotent).record.key
        end
      end
      keys.each_with_index { |key, index| set_effect_created_at(adapter.path, key, 1_000 + index) }

      assert_equal(keys, store.effect_census.map { |row| row.fetch(:effect_key) })
      assert_equal(keys.last(2), store.effect_census(limit: 2).map { |row| row.fetch(:effect_key) })
    end
  end

  def test_repeating_an_identical_non_ascii_receipt_is_idempotent
    receipts = {
      "task.utf8.result" => {status: :succeeded, result: {"reply" => "résumé — “quoted” ✅"}},
      "task.utf8.error" => {status: :failed, error: {"message" => "délai dépassé — réessayez"}}
    }
    with_effect_store do |_adapter, _app, store, execution_id|
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.effect",
        ttl: store.writer_ttl
      ) do |writer|
        receipts.each do |task_id, receipt|
          decision = prepare_effect(writer.effects, execution_id:, task_id:, safety: :idempotent)
          attempt = {key: decision.record.key, attempt_token: decision.attempt_token}
          writer.effects.start(**attempt)
          completed = writer.effects.complete(**attempt, **receipt)

          assert_equal completed, writer.effects.complete(**attempt, **receipt)
          assert_raises(Tamoz::CheckpointConflictError) do
            writer.effects.complete(**attempt, **receipt.transform_values do |v|
              v.is_a?(Hash) ? v.merge("more" => "é") : v
            end)
          end
        end
      end
    end
  end

  def test_effect_start_requires_current_graph_fence_but_late_receipt_does_not
    with_effect_store do |_adapter, _app, store, execution_id|
      old_effects = nil
      decision = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.old",
        ttl: store.writer_ttl
      ) do |writer|
        old_effects = writer.effects
        decision = prepare_effect(
          old_effects,
          execution_id:,
          safety: :unsafe
        )
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.new",
        ttl: store.writer_ttl
      ) do |_writer|
        assert_raises(Tamoz::LeaseLostError) do
          old_effects.start(
            key: decision.record.key,
            attempt_token: decision.attempt_token
          )
        end
      end

      started_effects = nil
      started = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.start",
        ttl: store.writer_ttl
      ) do |writer|
        started_effects = writer.effects
        started = prepare_effect(
          started_effects,
          execution_id:,
          task_id: "task.late",
          safety: :unsafe
        )
        started_effects.start(
          key: started.record.key,
          attempt_token: started.attempt_token
        )
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.takeover",
        ttl: store.writer_ttl
      ) do |_writer|
        receipt = started_effects.complete(
          key: started.record.key,
          attempt_token: started.attempt_token,
          status: :succeeded,
          result: {"late" => true}
        )
        assert_equal :succeeded, receipt.status
        assert_equal({"late" => true}, receipt.attempts.last.result)
      end
    end
  end

  def test_expired_unsafe_running_attempt_becomes_unknown_and_can_record_late_truth
    with_effect_store do |adapter, _app, store, execution_id|
      old_effects = nil
      decision = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.unsafe",
        ttl: store.writer_ttl
      ) do |writer|
        old_effects = writer.effects
        decision = prepare_effect(
          old_effects,
          execution_id:,
          task_id: "task.unsafe",
          safety: :unsafe
        )
        old_effects.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
      end
      expire_attempt(adapter.path, decision.attempt_token)

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.unsafe.recover",
        ttl: store.writer_ttl
      ) do |writer|
        recovery = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.unsafe",
          safety: :unsafe
        )
        assert_equal :unknown, recovery.action
        assert_equal :unknown, recovery.record.status
        assert_nil recovery.attempt_token
      end

      late = old_effects.complete(
        key: decision.record.key,
        attempt_token: decision.attempt_token,
        status: :succeeded,
        result: {"truth" => "target succeeded"}
      )
      assert_equal :succeeded, late.status
      assert_equal(
        {"truth" => "target succeeded"},
        late.attempts.last.result
      )
    end
  end

  def test_running_unsafe_attempt_from_an_old_fence_becomes_unknown_without_waiting
    with_effect_store do |_adapter, _app, store, execution_id|
      old_effects = nil
      decision = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.unsafe.old-fence",
        ttl: store.writer_ttl
      ) do |writer|
        old_effects = writer.effects
        decision = prepare_effect(
          old_effects,
          execution_id:,
          task_id: "task.unsafe.old-fence",
          safety: :unsafe
        )
        old_effects.start(key: decision.record.key, attempt_token: decision.attempt_token)
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.unsafe.takeover",
        ttl: store.writer_ttl
      ) do |writer|
        recovery = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.unsafe.old-fence",
          safety: :unsafe
        )
        assert_equal :unknown, recovery.action
        assert_equal :unknown, recovery.record.status
        assert_nil recovery.attempt_token
      end
    end
  end

  def test_late_old_success_is_retained_without_overwriting_new_succeeded_head
    with_effect_store do |adapter, _app, store, execution_id|
      old_effects = nil
      first = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.idempotent.old",
        ttl: store.writer_ttl
      ) do |writer|
        old_effects = writer.effects
        first = prepare_effect(
          old_effects,
          execution_id:,
          task_id: "task.idempotent",
          safety: :idempotent
        )
        old_effects.start(
          key: first.record.key,
          attempt_token: first.attempt_token
        )
      end
      expire_attempt(adapter.path, first.attempt_token)

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.idempotent.new",
        ttl: store.writer_ttl
      ) do |writer|
        second = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.idempotent",
          safety: :idempotent
        )
        assert_equal :execute, second.action
        writer.effects.start(
          key: second.record.key,
          attempt_token: second.attempt_token
        )
        writer.effects.complete(
          key: second.record.key,
          attempt_token: second.attempt_token,
          status: :succeeded,
          result: {"attempt" => 2}
        )
      end

      after_late = old_effects.complete(
        key: first.record.key,
        attempt_token: first.attempt_token,
        status: :succeeded,
        result: {"attempt" => 1}
      )
      assert_equal :succeeded, after_late.status
      assert after_late.requires_reconciliation
      assert_equal 2, after_late.attempts.length
      assert_equal(
        [{"attempt" => 1}, {"attempt" => 2}],
        after_late.attempts.map(&:result)
      )
    end
  end

  def test_human_resolution_is_audited_and_succeeded_head_is_not_overwritten
    with_effect_store do |adapter, _app, store, execution_id|
      journal = nil
      decision = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.resolve.start",
        ttl: store.writer_ttl
      ) do |writer|
        journal = writer.effects
        decision = prepare_effect(
          journal,
          execution_id:,
          task_id: "task.resolve",
          safety: :unsafe
        )
        journal.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
      end
      expire_attempt(adapter.path, decision.attempt_token)

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.resolve.human",
        ttl: store.writer_ttl
      ) do |writer|
        unknown = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.resolve",
          safety: :unsafe
        )
        assert_equal :unknown, unknown.action
        resolved = writer.effects.resolve(
          key: decision.record.key,
          status: :succeeded,
          actor: "operator.1",
          evidence: {"ticket" => "INC-1"}
        )
        assert_equal :succeeded, resolved.status
      end

      late = journal.complete(
        key: decision.record.key,
        attempt_token: decision.attempt_token,
        status: :failed,
        error: {"message" => "late target failure"}
      )
      assert_equal :succeeded, late.status
      assert late.requires_reconciliation
      assert_equal :failed, late.attempts.last.status
    end
  end

  def test_human_resolution_refuses_a_foreign_writer_row_scope
    with_effect_store do |_adapter, _app, store, execution_id|
      decision = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.start",
        ttl: store.writer_ttl
      ) do |writer|
        decision = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.scope",
          safety: :unsafe
        )
        writer.effects.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
      end
      expire_attempt(store.adapter.path, decision.attempt_token)
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.unknown",
        ttl: store.writer_ttl
      ) do |writer|
        assert_equal :unknown, prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.scope",
          safety: :unsafe
        ).action
      end

      store.open_writer(
        thread_id: "thread.b",
        namespace: [],
        owner_id: "owner.b.human",
        ttl: store.writer_ttl
      ) do |writer|
        assert_raises(Tamoz::CheckpointConflictError) do
          writer.effects.resolve(
            key: decision.record.key,
            status: :succeeded,
            actor: "operator.b",
            evidence: {"ticket" => "INC-2"}
          )
        end
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.human",
        ttl: store.writer_ttl
      ) do |writer|
        resolved = writer.effects.resolve(
          key: decision.record.key,
          status: :succeeded,
          actor: "operator.a",
          evidence: {"ticket" => "INC-2"}
        )
        assert_equal :succeeded, resolved.status
      end
    end
  end

  def test_reconciliation_refuses_a_foreign_writer_row_scope_but_not_a_lost_lease
    with_effect_store do |_adapter, _app, store, execution_id|
      decision = nil
      stale = nil
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.start",
        ttl: store.writer_ttl
      ) do |writer|
        decision = prepare_effect(
          writer.effects,
          execution_id:,
          task_id: "task.reconcile.scope",
          safety: :reconcilable
        )
        writer.effects.start(
          key: decision.record.key,
          attempt_token: decision.attempt_token
        )
      end
      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.recover",
        ttl: store.writer_ttl
      ) do |writer|
        stale = writer.effects
        assert_equal :reconcile, prepare_effect(
          stale,
          execution_id:,
          task_id: "task.reconcile.scope",
          safety: :reconcilable
        ).action
      end

      dispositions = %i[completed not_applied unknown]
      [["thread.b", []], ["thread.effects", ["child"]]].each do |thread_id, namespace|
        store.open_writer(
          thread_id:,
          namespace:,
          owner_id: "owner.foreign",
          ttl: store.writer_ttl
        ) do |writer|
          dispositions.each do |disposition|
            error = assert_raises(Tamoz::CheckpointConflictError) do
              writer.effects.reconcile(
                key: decision.record.key,
                disposition:,
                actor: "reconciler.foreign",
                evidence: {"observed" => "after"}
              )
            end
            assert_match(/outside the writer row scope/, error.message)
          end
        end
      end

      store.open_writer(
        thread_id: "thread.effects",
        namespace: [],
        owner_id: "owner.a.current",
        ttl: store.writer_ttl
      ) do |writer|
        assert_equal :reconcile, writer.effects.fetch(decision.record.key).status
        reconciled = stale.reconcile(
          key: decision.record.key,
          disposition: :completed,
          actor: "reconciler.a",
          evidence: {"observed" => "after"}
        )
        assert_equal :return, reconciled.action
        assert_equal :succeeded, reconciled.record.status
      end
    end
  end

  def test_durable_runner_rejects_an_unbound_effect_journal
    Dir.mktmpdir("tamoz-effect-context") do |directory|
      adapter = Tamoz::SQLite::Adapter.new(
        path: File.join(directory, "tamoz.db")
      )
      app = base_definition.compile(checkpointer: adapter)
      context = Tamoz::Context.new(
        run_id: "run.unbound",
        execution_id: "execution.unbound",
        request_id: "request.unbound",
        effects: Object.new
      )
      assert_raises(Tamoz::ConfigurationError) do
        app.durable_runner.deliver(
          {},
          thread: "thread.unbound",
          request_id: "request.unbound",
          context:
        )
      end
      adapter.close
    end
  end

  private

  def with_effect_store
    Dir.mktmpdir("tamoz-effects") do |directory|
      adapter = Tamoz::SQLite::Adapter.new(
        path: File.join(directory, "tamoz.db")
      )
      app = base_definition.compile(checkpointer: adapter)
      request = app.durable_runner.deliver(
        {},
        thread: "thread.effects",
        request_id: "request.setup"
      )
      yield adapter, app, app.checkpointer, request.execution_id
      adapter.close
    end
  end

  def set_effect_created_at(path, effect_key, created_at_ms)
    database = SQLite3::Database.new(path)
    database.execute(
      "UPDATE tamoz_effects SET created_at_ms = ? WHERE effect_key = ?",
      [created_at_ms, effect_key]
    )
  ensure
    database&.close
  end

  def base_definition
    Tamoz.graph(name: "effect-base", version: "1") do
      state :ready, default: false
      node(
        :finish,
        implementation_name: "effect.finish",
        version: "1"
      ) { |_state, _context| {ready: true} }
      edge Tamoz::START, :finish
      edge :finish, Tamoz::END
    end
  end

  def prepare_effect(
    effects,
    execution_id:,
    task_id: "task.effect",
    request_id: nil,
    safety:
  )
    effects.prepare(
      execution_id:,
      task_id:,
      call_index: 0,
      operation: "device.write",
      safety:,
      request: {"value" => 1},
      request_id:
    )
  end
end
