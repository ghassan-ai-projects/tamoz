# frozen_string_literal: true

require "digest"
require "monitor"
require "time"

require_relative "worker_runtime/deferred_model"

module Tamoz
  module Agent
    # The opened form of a runtime directory: one SQLite adapter, the stores bound
    # over it, and the sessions the worker drives.
    #
    # `RuntimeDirectory` is inert configuration and knows nothing about storage.
    # This is where that configuration becomes running machinery, and it is the
    # only place in the worker path that opens a database.
    #
    # One adapter, shared. Schedules, request inboxes and checkpoints live in the
    # same file precisely so the schedule store can claim an occurrence and
    # enqueue its request in a single transaction.
    class WorkerRuntime
      class Error < Tamoz::Agent::Error; end

      # A durable read or write this runtime could not complete.
      #
      # Separate from `Error` (which means "the operator configured something
      # impossible" and is permanent) because callers must treat the two
      # differently: an unavailable store is precisely the situation in which a
      # gate has to REFUSE rather than guess, and it may clear on the next poll.
      class StoreUnavailableError < Error; end

      MCP_RETRY_SECONDS = 60.0

      attr_reader :directory, :adapter, :delivery_sink, :approval_engine

      # ADR §2.3 teardown: the bound profile session's grants die with it.
      def close_approval_session
        return unless @approval_engine

        @bound_approval_sessions.each { |key| @approval_engine.close_session(key) }
        nil
      end

      # rubocop:disable Metrics/ParameterLists -- routing and its harness settings travel together
      def self.open(directory, model_factory:, lease_ttl: 30.0, delivery_sink: nil, routing: :legacy, harness: {},
                    transcriber: nil, image_reader: nil)
        # Deferred exactly as `run_durable` defers it: tamoz-agent must not load
        # the storage or channel packages at require time.
        require "tamoz/sqlite"
        require "tamoz/comms"
        require "tamoz/approval"
        runtime = new(directory, model_factory:, lease_ttl:, delivery_sink:, routing:, harness:, transcriber:,
                                 image_reader:)
        runtime.install_channel_delivery_sink unless delivery_sink
        runtime
      end
      # rubocop:enable Metrics/ParameterLists

      # rubocop:disable Metrics/ParameterLists -- routing and its harness settings travel together
      def initialize(directory, model_factory:, lease_ttl: 30.0, delivery_sink: nil, routing: :legacy, harness: {},
                     transcriber: nil, image_reader: nil)
        @directory = directory
        @model_factory = model_factory
        @transcriber = transcriber
        @image_reader = image_reader
        @routing = normalize_routing(routing)
        @harness = harness.transform_keys(&:to_sym)
        @harness[:subagents] ||= directory.subagents
        @harness[:result] ||= directory.result_kind

        # The channel projection is nil-safe by default (ADR-042): a worker
        # without a comms surface delivers nothing and never raises.
        @delivery_sink = delivery_sink || Tamoz::Comms::DeliverySink.null
        @adapter = build_adapter(lease_ttl)
        initialize_session_caches
        @approval_engine = build_approval_engine
      end
      # rubocop:enable Metrics/ParameterLists

      def path = @directory.path

      # A runtime with channel surfaces delivers terminal output through the
      # outbox (design §11); one without stays nil-safe. An unbound thread
      # still delivers nothing either way.
      def install_channel_delivery_sink
        return if @directory.channels.empty?

        install_delivery_sink(Tamoz::Comms::OutboxDeliverySink.new(adapter: @adapter, checkpoints: checkpoints))
      end

      # Install the delivery sink after construction. `open` uses this for the
      # channel projection; embedders and fixtures use it to install or wrap a
      # sink built from this runtime's own adapter/checkpoints — the public seam
      # that replaces reaching into @delivery_sink.
      def install_delivery_sink(sink)
        @delivery_sink = sink
      end

      def close
        @mcp_source&.close if defined?(@mcp_source)
        @retired_mcp_source&.close
        @adapter.close unless @adapter.closed?
      end

      # The bound checkpoint store. Taken from a session rather than bound
      # separately so the worker reads the inbox through exactly the codec the
      # sessions write it with.
      def checkpoints = metadata_session.app.checkpointer

      def backup(destination, **)
        @adapter.backup(destination, **)
      rescue Tamoz::SQLite::Error, Tamoz::ConfigurationError => e
        raise Error, "backup failed: #{e.message}"
      end

      def schedule_store
        @schedule_store ||= @adapter.bind_schedule_store(checkpoints)
      end

      # What the worker itself is allowed to do right now. A schedule's claim-time
      # grant is intersected with this, so scheduled authority can never exceed
      # the authority the operator currently gives the worker — a schedule written
      # last month cannot outrank today's configuration.
      def worker_grant
        {"scopes" => ["read"], "capabilities" => @directory.enabled_sources}
      end

      # Which trusted profile a thread runs under.
      #
      # This binding lives in the operator's runtime database, written when the
      # work was submitted — NOT in the request payload. Two reasons, and both
      # matter:
      #
      #   - The payload is graph state. Its keys are the session's declared state
      #     channels, and an extra key is a hard error rather than a silent
      #     passenger.
      #   - Authority must not travel with the work item. A queued payload is data;
      #     if it could name its own authority it would be one deserialization bug
      #     away from choosing it. The thread's authority is recorded once, by the
      #     command the operator ran, in a store only the operator can write.
      #
      # The binding names a profile; the profile's CONTENT always comes from the
      # runtime directory. Work can say "run me as `trusted`", and can never say
      # what `trusted` permits.
      THREAD_BINDINGS = %w[tamoz worker thread_profile].freeze

      def bind_thread_profile(thread_id, profile_id)
        return if profile_id.nil?

        existing = record(THREAD_BINDINGS, thread_id)
        if existing
          return if existing.fetch('profile') == profile_id

          raise Tamoz::StoreConflictError,
                "thread #{thread_id.inspect} is already bound to profile #{existing.fetch('profile').inspect}"
        end

        digest = profile(profile_id)&.canonical_digest
        durable("thread profile binding for #{thread_id.inspect}") do
          upsert(THREAD_BINDINGS, thread_id,
                 {"profile" => profile_id, "profile_digest" => digest}.compact)
        end
      end

      # A schedule's task text, addressed by the digest its `payload_ref` records.
      # Stored in the operator's runtime database, so the thing a schedule will
      # ask for cannot be rewritten by the workspace the agent works on.
      SCHEDULE_PAYLOADS = %w[tamoz scheduler payload].freeze
      SCHEDULE_TOMBSTONES = %w[tamoz scheduler tombstone].freeze

      def store_schedule_payload(schedule_id, task)
        text = String(task)
        digest = "sha256:#{Digest::SHA256.hexdigest("tamoz.scheduler.payload.v1\n#{text}")}"
        durable("schedule payload #{schedule_id.inspect}") do
          upsert(SCHEDULE_PAYLOADS, schedule_id, {"task" => text, "digest" => digest})
        end
        digest
      end

      def schedule_payload(schedule_id)
        durable("schedule payload #{schedule_id.inspect}") do
          record(SCHEDULE_PAYLOADS, schedule_id)&.fetch("task", nil)
        end
      end

      # A removed schedule is disabled AND tombstoned, so a later `schedule add`
      # with the same id cannot silently inherit the removed one's stored task.
      #
      # The delete is the half that matters and its failure is NOT swallowed: a
      # tombstone written over a surviving payload is exactly the state this
      # method exists to prevent.
      def tombstone_schedule(schedule_id)
        durable("schedule tombstone #{schedule_id.inspect}") do
          upsert(SCHEDULE_TOMBSTONES, schedule_id, {"removed_at" => Time.now.utc.iso8601})
          # The store is versioned: a delete without the head version is a
          # blind write and the CAS refuses it. This delete therefore failed on
          # EVERY removal, and the blanket rescue that used to sit here turned
          # that into silence — the tombstone was written and the task text it
          # was supposed to retire stayed in the store.
          store = @adapter.store
          version = store.head_version(SCHEDULE_PAYLOADS, schedule_id)
          store.delete(SCHEDULE_PAYLOADS, schedule_id, if_version: version) if version
        end
      end

      # The occurrence a thread is currently working on.
      #
      # This exists because a turn that stops to ask a human COMPLETES its
      # request: the request was delivered and ran: it is the SESSION that is
      # paused, not the request. So the inbox goes empty while the work is very
      # much unfinished, and neither the inbox nor an in-memory set in the worker
      # can answer "what is still open" across a restart.
      #
      # The record is opened when the worker claims and closed when the thread
      # reaches a terminal state, so it is also the durable identity that lets an
      # approval resume the SAME occurrence rather than starting a new one.
      OPEN_OCCURRENCES = %w[tamoz worker occurrence].freeze
      CHILD_TASKS = %w[tamoz worker child_task].freeze
      CHILD_BINDINGS = %w[tamoz worker child_binding].freeze
      CHILD_ADOPTIONS = %w[tamoz worker child_adoption].freeze
      CHILD_BUDGETS = %w[tamoz worker child_budget].freeze
      CHILD_ACTIVE_STATUSES = %w[pending running].freeze
      CHILD_VIEW_TERMINAL_STATUSES = %i[completed failed blocked].freeze

      def create_child_task(child_task, parent_profile:)
        unless child_task.is_a?(ChildTask)
          raise ArgumentError, "child_task must be a Tamoz::Agent::ChildTask"
        end

        child_task.assert_narrowed_to!(parent_profile)

        durable("create child task #{child_task.child_id.inspect}") do
          existing = @adapter.store.get(CHILD_TASKS, child_task.child_id)
          if existing && !existing.deleted
            stored = ChildTask.from_h(existing.value)
            return stored if stored.to_h == child_task.to_h

            raise Tamoz::StoreConflictError,
                  "child task #{child_task.child_id.inspect} is already bound to different content"
          end
          upsert(CHILD_TASKS, child_task.child_id, child_task.to_h)
          child_task
        end
      end

      def enqueue_child_task(child_task, parent_profile:)
        reserve_child_slot!(child_task, parent_profile:) if child_active?(child_task)
        begin
          profile_id = parent_profile.fetch('profile_id')
          stored = create_child_task(child_task, parent_profile:)
          persist_child_authority_binding(stored, profile_id)
          bind_thread_profile(stored.child_id, profile_id)
          enqueue_child_request(stored)
          stored
        rescue StandardError
          release_child_slot!(child_task) if child_active?(child_task)
          raise
        end
      end

      def reconcile_child_requests(limit: 500)
        child_tasks(limit:).filter_map { |child| reconcile_child_request(child) }
      end

      def settle_child_task(child_id, view)
        child = child_task(child_id)
        return unless child && CHILD_ACTIVE_STATUSES.include?(child.status)
        return unless CHILD_VIEW_TERMINAL_STATUSES.include?(view.status)

        receipt = child_completion_receipt(child_id, view)
        transition_child_task(child_id) do |current|
          next current unless CHILD_ACTIVE_STATUSES.include?(current.status)

          case view.status
          when :completed then current.complete(receipt:)
          when :failed then current.fail(receipt:)
          else current.unknown(receipt:)
          end
        end
      end

      def enqueue_child_request(child)
        checkpoints.enqueue_request(
          thread_id: child.child_id,
          request_id: child_request_id(child.child_id),
          operation: :turn,
          payload: { 'task' => child.task },
          delivery: :queue
        )
      end

      def child_task(child_id)
        durable("child task #{child_id.inspect}") do
          value = record(CHILD_TASKS, String(child_id))
          value && ChildTask.from_h(value)
        end
      end

      def transition_child_task(child_id)
        durable("transition child task #{child_id.inspect}") do
          entry = load_child_task_entry!(child_id)

          next_task = yield ChildTask.from_h(entry.value)
          validate_child_transition!(child_id, next_task)

          @adapter.store.put(CHILD_TASKS, String(child_id), next_task.to_h, if_version: entry.version)
          release_child_slot!(next_task) unless CHILD_ACTIVE_STATUSES.include?(next_task.status)
          next_task
        end
      end

      def child_tasks(limit: 500)
        durable("child tasks") do
          @adapter.store.each(CHILD_TASKS, limit:).filter_map do |entry|
            ChildTask.from_h(entry.value) unless entry.deleted
          end
        end
      end

      def adopt_child_task(child_id, parent_thread_id:)
        child = child_task(child_id)
        raise Tamoz::StoreConflictError, "child task #{child_id.inspect} does not exist" unless child
        unless child.parent_thread_id == String(parent_thread_id)
          raise Tamoz::Agent::ToolPolicyError, 'child adoption parent does not match'
        end
        raise Tamoz::StoreConflictError, "child task #{child_id.inspect} is not terminal" unless child.adoptable?

        durable("adopt child task #{child_id.inspect}") do
          existing = record(CHILD_ADOPTIONS, child.child_id)
          if existing
            raise Tamoz::StoreConflictError, 'child adoption is bound to a different completion' unless
              existing.fetch('completion_digest') == child.completion_digest

            return existing
          end

          adoption = {
            'child_id' => child.child_id,
            'parent_thread_id' => child.parent_thread_id,
            'parent_request_id' => child.parent_request_id,
            'status' => child.status,
            'completion_digest' => child.completion_digest,
            'adopted_at' => Time.now.utc.iso8601
          }
          upsert(CHILD_ADOPTIONS, child.child_id, adoption)
          adoption
        end
      end

      def child_adoption(child_id)
        durable("child adoption #{child_id.inspect}") { record(CHILD_ADOPTIONS, String(child_id)) }
      end

      def open_occurrence(thread_id, occurrence_id)
        durable("open occurrence for #{thread_id.inspect}") do
          upsert(OPEN_OCCURRENCES, thread_id,
                 {"occurrence_id" => occurrence_id, "opened_at" => Time.now.utc.iso8601})
        end
      end

      def close_occurrence(thread_id)
        durable("open occurrence for #{thread_id.inspect}") do
          @adapter.store.delete(OPEN_OCCURRENCES, thread_id,
                                if_version: @adapter.store.head_version(OPEN_OCCURRENCES, thread_id))
        end
      end

      # Durable terminal failure of a request whose claim raised before it
      # completed (worker hot-loop fix): the row leaves pending_threads instead
      # of being re-claimed every poll.
      def durably_fail_request(thread_id, request_id, reason:)
        checkpoints.open_writer(
          thread_id:,
          namespace: [],
          owner_id: "worker:#{Process.pid}",
          ttl: checkpoints.writer_ttl
        ) do |writer|
          writer.terminal_fail(request_id:, operation: :turn, reason:)
        end
      end

      def occurrence_for(thread_id)
        durable("open occurrence for #{thread_id.inspect}") do
          record(OPEN_OCCURRENCES, thread_id)&.fetch("occurrence_id", nil)
        end
      end

      def open_occurrences(limit: 500)
        durable("open occurrences") do
          @adapter.store.each(OPEN_OCCURRENCES, limit:).map do |entry|
            {thread_id: entry.key, occurrence_id: entry.value["occurrence_id"],
             opened_at: entry.value["opened_at"]}
          end
        end
      end

      # How much of a thread's budget has been spent, measured from durable
      # evidence rather than from anything the run reports about itself.
      #
      # Model calls are counted from the effect journal: every model call is
      # dispatched as an effect with operation `model.generate.<stage>`, so the
      # journal is already an accurate, crash-surviving ledger. Wall clock is
      # measured from the occurrence record the worker opened at claim time.
      #
      # Nothing the agent produces participates in either number. There is no
      # state channel, tool or model output that reaches them, which is what
      # "the agent may never widen its own budget" has to mean structurally.
      # The budgets governing a thread, from the profile bound to it. Operator
      # authority, resolved the same way every other authority decision is.
      # `nil` here means one thing only: this profile asked for no ceiling. It
      # must never mean "the profile could not be read" — that answer would
      # convert a bounded thread into an unbounded one at the moment the store
      # got sick, which is precisely when a ceiling matters most.
      def thread_budgets(thread_id)
        durable("budgets for #{thread_id.inspect}") do
          binding = record(THREAD_BINDINGS, thread_id)
          next nil if binding.nil? || binding.fetch("profile", nil).nil?

          resolved = validate_thread_profile(binding, thread_id)
          resolved && resolved.budgets
        end
      end

      MODEL_CALL_OPERATIONS = %w[model.generate model.converse].freeze

      def budget_usage(thread_id)
        durable("budget usage for #{thread_id.inspect}") do
          model_calls = checkpoints.effect_census.count do |row|
            row[:thread_id] == thread_id && row[:operation].to_s.start_with?(*MODEL_CALL_OPERATIONS)
          end
          {"model_calls" => model_calls, "wall_clock_seconds" => occurrence_age_seconds(thread_id)}
        end
      end

      def occurrence_age_seconds(thread_id)
        durable("occurrence age for #{thread_id.inspect}") do
          opened = occurrence_opened_at(thread_id)
          next 0.0 unless opened

          (Time.now.utc - opened).to_f
        end
      end

      def occurrence_age_milliseconds(thread_id)
        durable("occurrence age for #{thread_id.inspect}") do
          opened = occurrence_opened_at(thread_id)
          next 0 unless opened

          [(Time.now.utc - opened).to_f * 1_000, 0].max.round
        end
      end

      def occurrence_opened_at(thread_id)
        opened = record(OPEN_OCCURRENCES, thread_id)&.fetch("opened_at", nil)
        opened && Time.parse(opened)
      end

      # A stop caused by a spent budget. Durable so `tamoz status` can report it
      # after the worker has exited, and keyed by occurrence so an operator can
      # see which piece of work hit which ceiling.
      BUDGET_EXHAUSTIONS = %w[tamoz worker budget_exhaustion].freeze

      def record_budget_exhaustion(thread_id, occurrence_id, budget:, detail:)
        durable("budget exhaustion for #{thread_id.inspect}/#{occurrence_id.inspect}") do
          upsert(BUDGET_EXHAUSTIONS, "#{thread_id}/#{occurrence_id}",
                 {"thread_id" => thread_id, "occurrence_id" => occurrence_id,
                  "budget" => budget, "detail" => String(detail)[0, 500],
                  "stopped_at" => Time.now.utc.iso8601})
        end
      end

      def budget_exhaustion(thread_id, request_id)
        durable("budget exhaustion for #{thread_id.inspect}/#{request_id.inspect}") do
          record(BUDGET_EXHAUSTIONS, "#{thread_id}/#{request_id}")
        end
      end

      def budget_exhaustions(limit: 500)
        durable("budget exhaustions") do
          @adapter.store.each(BUDGET_EXHAUSTIONS, limit:).map { |entry| entry.value }
        end
      end

      SCHEDULED_WORK_SCHEMA = "tamoz.scheduled_work.v1"
      OCCURRENCE_TERMINAL_STATES = %w[succeeded failed cancelled unknown skipped coalesced].freeze

      # The schedule store owns schedule/occurrence state; the worker owns the
      # operator's current grant. This projection joins them without treating a
      # queued or delivered request as execution success.
      def scheduled_work(limit: 500)
        store = schedule_store
        return [] unless store.respond_to?(:list_schedules)

        durable("scheduled work") do
          store.list_schedules(limit:).map { |schedule| scheduled_work_projection(store, schedule) }
        end
      rescue StoreUnavailableError => error
        [{
          "schema" => SCHEDULED_WORK_SCHEMA,
          "task_state" => "unavailable",
          "effect_state" => "unknown",
          "capability_state" => "unknown",
          "delivery_state" => "unknown",
          "phase" => "unknown",
          "next_action" => "inspect",
          "error_category" => "schedule_store_unavailable",
          "error" => error.message.byteslice(0, 512)
        }]
      end

      def scheduled_work_projection(store, schedule)
        occurrence = latest_schedule_occurrence(store, schedule)
        grant = Tamoz::Scheduler::GrantIntersector.intersect(
          schedule.capability_grant, worker_grant
        )
        scheduled_work_document(schedule, occurrence, grant)
      end

      def latest_schedule_occurrence(store, schedule)
        store.list_occurrences(
          schedule_id: schedule.id, limit: 100
        ).max_by { |entry| [entry.updated_at, entry.occurrence_id] }
      end

      def schedule_occurrence(request_id)
        store = schedule_store
        return unless store.respond_to?(:occurrence_for_request)

        durable("scheduled occurrence #{request_id.inspect}") do
          store.occurrence_for_request(request_id)
        end
      end

      # Human decisions about paused work, recorded by `tamoz approve` and the
      # channel gateway, consumed by the worker.
      #
      # A decision is DURABLE and binds the exact interrupt set it answers
      # (interrupt_digest), so a decision for one question can never answer a
      # later one in the same occurrence (design §9). Records live in the
      # runtime database through the Comms DecisionStore contract; the worker
      # only reads, claims and consumes them. There is no code path that writes
      # one on the worker's behalf, which is what makes "headless never becomes
      # approval" a structural property rather than a promise.
      DECISION_CLAIM_TTL_S = 30.0

      def decision_store
        @decision_store ||= @adapter.bind_comms_decision_store
      end

      # The newest unexpired pending decision matching the exact interrupt set,
      # or nil. `nil` means "no human has answered yet" and nothing else; a
      # read error must not borrow that meaning, or a recorded approval would
      # leave the work parked forever with no signal anywhere.
      # :reek:LongParameterList -- mirrors the DecisionStore contract signature.
      def pending_decision(thread_id, occurrence_id, interrupt_digest:, now:)
        durable("decision for #{thread_id.inspect}/#{occurrence_id.inspect}") do
          wire = decision_store.pending_decision_for(
            thread_id:, occurrence_id:, interrupt_digest:, now:
          )
          wire && Tamoz::Comms::DecisionRecord.from_wire(wire)
        end
      end

      # Fenced lease on one decision. An expired claim lease releases the
      # record back to claimable, so a crash before the resume enqueue is
      # recovered by re-claiming on the next pass — never by duplicating work.
      # :reek:LongParameterList -- mirrors the DecisionStore contract signature.
      def claim_decision(decision_id, owner:, fence:, now:)
        durable("claim decision #{decision_id.inspect}") do
          decision_store.claim_decision(
            decision_id:, owner:, fence:,
            claim_expires_at: now + DECISION_CLAIM_TTL_S, now:
          )
        end
      end

      def consume_decision(decision_id, now:)
        durable("consume decision #{decision_id.inspect}") do
          decision_store.consume_decision(decision_id:, now:)
        end
      end

      # The operator/CLI side of the contract: writes one pending decision.
      def record_decision(record)
        durable("record decision for #{record.thread_id.inspect}") do
          decision_store.insert_decision(record.wire)
        end
      end

      # The runtime store is versioned and refuses a blind second write. These
      # records are operator configuration that legitimately changes — a schedule
      # gets a new task, a thread a new profile — so writing one means replacing
      # the current version, not adding a first one.
      def upsert(namespace, key, value)
        @adapter.store.put(namespace, key, value,
                           if_version: @adapter.store.head_version(namespace, key))
      end

      # Every durable read and write in this file goes through here.
      #
      # The rule this replaces a set of blanket rescues with: a gate that cannot
      # reach its evidence REFUSES; it never assumes the permissive answer.
      # Returning `nil`/`[]`/zeros on a storage failure turned "we do not know
      # what this thread has spent" into "it has spent nothing" — the one answer
      # that lets an unattended run spend without a ceiling — and turned "the
      # human's approval could not be read" into "no human has answered".
      #
      # So the failure keeps an identity and reaches the caller. The worker's
      # per-thread containment parks that thread, the schedule pass reports a
      # `schedule.error`, and an operator sees a real error instead of a
      # healthy-looking zero. Configuration errors (`Error`, e.g. an unknown
      # profile) pass through unchanged: they are already the right answer.
      def durable(what)
        yield
      rescue Tamoz::Error
        raise
      rescue StandardError => error
        raise StoreUnavailableError, "#{what} is unavailable: #{error.class}: #{error.message}"
      end

      def child_active?(child)
        CHILD_ACTIVE_STATUSES.include?(child.status)
      end

      def child_budget_key(child)
        "#{child.parent_thread_id}/#{child.parent_request_id}"
      end

      def reserve_child_slot!(child, parent_profile:)
        limit = child_concurrency_limit(parent_profile)

        durable("reserve child capacity for #{child.parent_thread_id.inspect}") do
          with_child_budget_retry do |store|
            key = child_budget_key(child)
            entry, current = child_budget_state(store, key, limit)
            active = Array(current['active_child_ids'])
            return if active.include?(child.child_id)

            enforce_child_capacity!(current, active, limit)

            store.put(
              CHILD_BUDGETS, key,
              current.merge('limit' => limit, 'active_child_ids' => active + [child.child_id]),
              if_version: entry&.version
            )
          end
        end
      end

      def child_concurrency_limit(parent_profile)
        limit = Integer(parent_profile.fetch('max_child_concurrency'))
        raise ToolPolicyError, 'child delegation concurrency budget is exhausted' if limit < 1

        limit
      end

      def release_child_slot!(child)
        durable("release child capacity for #{child.parent_thread_id.inspect}") do
          with_child_budget_retry do |store|
            release_child_capacity(store, child)
          end
        end
      end

      def release_child_capacity(store, child)
        key = child_budget_key(child)
        entry = store.get(CHILD_BUDGETS, key)
        return unless entry && !entry.deleted

        active = Array(entry.value['active_child_ids'])
        return unless active.include?(child.child_id)

        store.put(
          CHILD_BUDGETS, key,
          entry.value.merge('active_child_ids' => active - [child.child_id]),
          if_version: entry.version
        )
      end

      def child_budget_state(store, key, limit)
        entry = store.get(CHILD_BUDGETS, key)
        current = if entry && !entry.deleted
                    entry.value
                  else
                    { 'limit' => limit, 'active_child_ids' => [] }
                  end
        [entry, current]
      end

      def enforce_child_capacity!(current, active, limit)
        return if current['limit'] == limit && active.length < limit

        raise ToolPolicyError, 'child delegation concurrency budget is exhausted'
      end

      def with_child_budget_retry
        attempts = 0
        begin
          yield @adapter.store
        rescue Tamoz::StoreConflictError
          attempts += 1
          retry if attempts < 3
          raise ToolPolicyError, 'child delegation concurrency reservation conflicted'
        end
      end

      # The record at (namespace, key), or nil when there is none.
      #
      # `Store#get` does NOT return nil for a deleted key: the head row
      # survives as a tombstone and the entry comes back with `deleted` set and
      # a nil value. Every reader here wants "is there a record", so the check
      # lives once instead of six `entry && entry.value["x"]` chains that all
      # raise NoMethodError the moment their key is deleted.
      # :reek:FeatureEnvy :reek:NilCheck -- reading a StoreEntry's liveness IS
      # this method's entire job, and collapsing "absent" and "deleted" into one
      # nil is the point: no caller distinguishes them.
      def record(namespace, key)
        entry = @adapter.store.get(namespace, key)
        return nil if entry.nil? || entry.deleted

        entry.value
      end

      # `nil` means "this thread is bound to no profile", which the session
      # builder reads as read-only authority. An unreadable binding is NOT that:
      # silently downgrading it would run the work under the wrong authority
      # rather than refusing to run it.
      def thread_profile(thread_id)
        thread_binding(thread_id)&.fetch("profile", nil)
      end

      def thread_binding(thread_id)
        durable("profile binding for #{thread_id.inspect}") do
          record(THREAD_BINDINGS, thread_id)
        end
      end

      # Resolve the profile a thread is bound to, refusing if the on-disk
      # profile drifted from the digest pinned when the thread was bound — the
      # same fence the child authority path enforces. A widened profile must
      # never reach the model under a stale binding.
      def validate_thread_profile(binding, thread_id)
        resolved = profile(binding.fetch("profile"))
        expected = binding.fetch("profile_digest", nil)
        return resolved if expected && resolved && resolved.canonical_digest == expected

        raise ToolPolicyError,
              "thread #{thread_id.inspect} authority profile changed after binding"
      end

      # The session that will drive `thread_id`, under the authority bound to it.
      def session_for(thread_id)
        child = child_task(thread_id)
        return session_for_child(child) if child

        binding = thread_binding(thread_id)
        profile_id = binding&.fetch("profile", nil)
        return session_for_profile(nil) if profile_id.nil?

        resolved = validate_thread_profile(binding, thread_id)
        @monitor.synchronize do
          retry_missing_mcp_servers
          @sessions[profile_id] ||= build_session(profile_id, resolved_profile: resolved)
        end
      end

      def session_for_child(child)
        binding = child_authority_binding(child)
        profile_id = binding.fetch('parent_profile_id')
        resolved = child_profile_for(binding)

        @monitor.synchronize do
          key = ['child', child.child_id]
          @sessions[key] ||= with_child_delegation_context(child) do
            build_child_session(child, profile_id, resolved)
          end
        end
      end

      def build_child_session(child, profile_id, resolved_profile)
        build_session(
          profile_id,
          allowed_tools: child_local_tools(child.capability_profile.fetch('capabilities', [])),
          mcp: nil,
          resolved_profile:,
          # A child's task is written by the parent model, so it can never stand in for the user.
          memory: nil
        )
      end

      private :scheduled_work_projection, :latest_schedule_occurrence,
              :child_concurrency_limit, :release_child_capacity, :build_child_session

      def child_delegation_context
        Thread.current[:tamoz_agent_child_delegation_context]
      end

      def with_child_delegation_context(child)
        previous = Thread.current[:tamoz_agent_child_delegation_context]
        Thread.current[:tamoz_agent_child_delegation_context] = {
          current_depth: child.depth,
          remaining_depth: child.delegation_policy.fetch('remaining_depth'),
          remaining_concurrency: child.delegation_policy.fetch('remaining_concurrency'),
          capabilities: child.capability_profile.fetch('capabilities')
        }.freeze
        yield
      ensure
        Thread.current[:tamoz_agent_child_delegation_context] = previous
      end

      def session_for_profile(profile_id)
        @monitor.synchronize do
          retry_missing_mcp_servers
          @sessions[profile_id] ||= build_session(profile_id)
        end
      end

      # The engine's policy is only current until the operator reloads. Every
      # poll pass and every session start compares the persisted active-policy
      # pointer against the live rev; a difference loads from the persisted
      # path (ADR §1.5). A document that fails to load never reached the
      # pointer through the CLI, so the fail direction is keep-running.
      def sync_approval_policy
        pointer = @adapter.bind_approval_active_policy.read
        return unless pointer
        return if pointer.fetch(:rev) == @approval_engine.policy.policy_rev

        # Engine#reload adopts whatever loads, so validate against the rev the
        # CLI recorded first: a file drifted past that rev must not activate.
        candidate = Tamoz::Approval::PolicyDocument.load(
          pointer.fetch(:path),
          evidence_symbols: Tamoz::Comms::AuthorityEvidence.members
        )
        return nil unless candidate.policy_rev == pointer.fetch(:rev)

        @approval_engine.reload(candidate)
      rescue Tamoz::Approval::InvalidPolicyError
        nil
      end

      def canonical_session = session_for_profile(nil)

      # The local capabilities available without materializing any remote source.
      # Remote tools are intentionally absent until an explicit session build.
      def capability_catalog
        durable("capability catalog") { local_capability_catalog }
      end

      # Configuration-only capability visibility. `peek` validates the sealed
      # operator declaration and reports remote sources as unmaterialized; it
      # never starts a process or opens a network connection.
      def capability_peek
        {
          "local" => capability_catalog,
          "mcp" => McpSourceBuilder.new(@directory).peek
        }.freeze
      end

      def head_request(thread_id)
        entry = checkpoints.pending_threads(limit: 200)
                           .find { |row| row.fetch(:thread_id) == thread_id }
        return nil unless entry

        checkpoints.fetch_request(thread_id:, request_id: entry.fetch(:head_request_id))
      end

      # A profile id names a file inside the runtime directory, so it is a
      # filename and nothing more. Anything with a separator, a traversal segment,
      # or an exotic character is refused before it reaches the filesystem —
      # `../../somewhere/else` must never resolve to a profile.
      PROFILE_ID_PATTERN = /\A[A-Za-z0-9][A-Za-z0-9_\-.]{0,63}\z/
      RESERVED_PROFILE_IDS = %w[. ..].freeze

      # A profile named by a request must exist in the runtime directory. An
      # unknown name is refused rather than silently downgraded to "no profile" —
      # a typo must not quietly become weaker authority that still runs.
      #
      # Memoized under the same monitor as `session_for_profile`, because
      # `Profile.load` WRITES the adoption registry: with `concurrency > 1` an
      # unguarded memo is two threads writing one file, not merely duplicated
      # work.
      def profile(profile_id)
        return nil if profile_id.nil?

        @monitor.synchronize { @profiles[profile_id] ||= load_profile(profile_id) }
      end

      def load_profile(profile_id)
        path = profile_path(profile_id)
        unless File.exist?(path)
          raise Error, "profile #{profile_id.inspect} is not in #{@directory.profiles_path}"
        end

        # Auto-adopted, and only because of where it lives. `Profile.load`
        # still enforces private permissions, a symlink-safe read, and that the
        # profile sits OUTSIDE the workspace it grants authority over. On top of
        # that, this file is inside a 0700 runtime directory that only the
        # operator can write. The interactive adoption prompt exists to stop an
        # untrusted CHECKOUT from supplying authority; nothing here came from a
        # checkout. A worker has no terminal to prompt at, and prompting is not
        # something to fake.
        Profile.load(path, env: {"TAMOZ_CONFIG_HOME" => @directory.path},
                           confirm_adoption: ->(_document) { true })
      end

      def profile_path(profile_id)
        id = String(profile_id)
        if RESERVED_PROFILE_IDS.include?(id) || !PROFILE_ID_PATTERN.match?(id)
          raise Error,
                "profile id #{profile_id.inspect} is not a valid name " \
                "(letters, digits, underscore, dash and dot only)"
        end

        path = File.join(@directory.profiles_path, "#{id}.yaml")
        expanded = File.expand_path(path)
        root = File.expand_path(@directory.profiles_path)
        unless expanded.start_with?("#{root}#{File::SEPARATOR}")
          raise Error, "profile id #{profile_id.inspect} escapes #{root}"
        end

        expanded
      end

      # The compiled skill snapshot, or the empty one.
      #
      # Skills are only ever DISCOVERED from the operator's own directory — never
      # by scanning the workspace. A skill body is instructions the agent will
      # follow, so letting the tree under repair supply one would be the plainest
      # possible content-grants-authority failure.
      #
      # Compiling produces a content-addressed snapshot; rejections are kept so an
      # operator can see what was refused rather than wondering why a skill never
      # appeared.
      def skills_snapshot
        return Tamoz::Skills.empty unless @directory.enabled_sources.include?("skills")

        @skills_snapshot ||= begin
          settings = @directory.source_settings("skills")
          root = @directory.skills_root
          Tamoz::Skills.operator_snapshot(root: (root if settings.key?("root") || File.directory?(root)),
                                          workspace_root: @directory.workspace_root,
                                          bundled: settings["bundled"] == true)
        end
      end

      # The three-layer memory engine, when the operator asked for one.
      #
      # `tenant` scopes the memory namespace and `owner` is the identity episodes
      # are admitted under; both come from operator configuration, never from a
      # task, a model, or the workspace. Memory is EVIDENCE the agent may read —
      # it is never allowed to alter policy, which is why nothing in this path
      # touches the profile or the capability surface.
      def memory_engine
        return nil unless @directory.enabled_sources.include?("memory")

        @memory_engine ||= Memory::Engine.new(
          tenant: @directory.source_settings("memory")["tenant"] || "default",
          adapter: @adapter
        )
      end

      def memory_owner
        @directory.source_settings("memory")["owner"] || "operator"
      end

      # What an operator needs to see about memory without a second UI: whether it
      # is on, and under which tenant/owner the episodes are being written.
      def memory_summary
        return {"enabled" => false} unless memory_engine

        {"enabled" => true, "tenant" => memory_engine.tenant, "owner" => memory_owner}
      rescue StandardError => error
        {"enabled" => false, "error" => error.message}
      end

      # The governed MCP source (which is also how websearch arrives), built once per runtime because each
      # server is a supervised subprocess, and rebuilt while a configured server is missing from it.
      def mcp_source
        return @mcp_source if defined?(@mcp_source)

        builder = McpSourceBuilder.new(@directory)
        @mcp_source = builder.build
        @mcp_retry_at = builder.missing.empty? ? nil : monotonic_now + MCP_RETRY_SECONDS
        @mcp_source
      rescue Tamoz::Error, SystemCallError, IOError => e
        warn "tamoz: the MCP source could not be built (#{e.class.name.split('::').last}: #{e.message}); " \
             'running without its tools'
        @mcp_retry_at = nil
        @mcp_source = nil
      end

      # A server never reached has no tools in this source: at most once a minute the next session is built on a
      # fresh source that tries it again. The replaced source stays open one retry longer, since a turn may still be
      # calling through it; child sessions carry no MCP source and stay.
      def retry_missing_mcp_servers
        return unless @mcp_retry_at && monotonic_now >= @mcp_retry_at

        @retired_mcp_source&.close
        @retired_mcp_source = @mcp_source
        remove_instance_variable(:@mcp_source)
        @mcp_retry_at = nil
        @sessions.select! { |key, _| key.is_a?(Array) }
      end

      def monotonic_now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def local_capability_catalog
        local_toolbox.names.sort.freeze
      end

      WORK_LIMITS = %w[max_model_calls max_tool_calls max_seconds].freeze

      private

      def scheduled_work_document(schedule, occurrence, grant)
        state = occurrence&.state&.to_s || "not_materialized"
        revoked = grant.fetch("status") == :revoked
        paused = !schedule.enabled || revoked
        {
          "schema" => SCHEDULED_WORK_SCHEMA,
          "schedule_id" => schedule.id,
          "schedule_revision" => schedule.revision,
          "definition_digest" => schedule.definition_digest,
          "occurrence_id" => occurrence&.occurrence_id,
          "request_id" => occurrence&.request_id,
          "execution_state" => state,
          "task_state" => paused ? "paused" : scheduled_task_state(state),
          "effect_state" => scheduled_effect_state(state),
          "capability_state" => grant.fetch("status").to_s,
          "delivery_state" => scheduled_delivery_state(state),
          "delivery_outcome" => scheduled_delivery_state(state),
          "phase" => scheduled_phase(schedule, occurrence, revoked),
          "pause_reason" => schedule_pause_reason(schedule, revoked),
          "authority_revision" => schedule.revision,
          "grant_revision" => Tamoz::Core.digest(
            "tamoz.scheduler.grant.v1\n", schedule.capability_grant
          ),
          "effective_grant" => grant.fetch("effective"),
          "next_action" => scheduled_next_action(schedule, state, revoked)
        }.compact
      end

      def scheduled_task_state(state)
        %w[due claimed enqueued running].include?(state) ? "active" : "terminal"
      end

      def scheduled_effect_state(state)
        case state
        when "running" then "running"
        when *OCCURRENCE_TERMINAL_STATES then "terminal"
        else "pending"
        end
      end

      def scheduled_delivery_state(state)
        case state
        when "enqueued" then "enqueued"
        when "running" then "delivered"
        when *OCCURRENCE_TERMINAL_STATES then "settled"
        else "pending"
        end
      end

      def scheduled_phase(schedule, occurrence, revoked)
        return "paused" unless schedule.enabled
        return "blocked" if revoked
        return "scheduled" unless occurrence

        case occurrence.state.to_s
        when "running" then "running"
        when *OCCURRENCE_TERMINAL_STATES then "terminal"
        else "queued"
        end
      end

      def schedule_pause_reason(schedule, revoked)
        return "schedule_disabled" unless schedule.enabled
        return "authority_revoked" if revoked

        nil
      end

      def scheduled_next_action(schedule, state, revoked)
        return "resume_schedule" unless schedule.enabled
        return "review_authority" if revoked
        return "wait_for_due_occurrence" if state == "not_materialized"
        return "reconcile_unknown_outcome" if state == "unknown"

        "inspect"
      end

      def local_toolbox
        @local_toolbox ||= Toolbox.new(
          root: @directory.workspace_root,
          allow_changes: false,
          checks: {},
          skills: skills_snapshot
        )
      end

      def metadata_session
        @metadata_session ||= Session.new(
          model: DeferredModel.new { @model_factory.call(profile: nil) },
          toolbox: local_toolbox,
          checkpointer: @adapter,
          routing: @routing
        )
      end

      def build_session(profile_id, allowed_tools: nil, mcp: mcp_source, resolved_profile: nil, memory: memory_engine)
        resolved = resolved_profile || profile(profile_id)
        toolbox = session_toolbox(resolved, allowed_tools:)
        session_key = bind_approval_session(profile_id)

        engine = memory
        Session.new(
          approval_engine: @approval_engine,
          approval_session_id: session_key,
          # Deferred like metadata_session: status/queue projections must not
          # require a provider on the machine they inspect.
          model: DeferredModel.new { @model_factory.call(profile: resolved) },
          toolbox:,
          checkpointer: @adapter,
          profile: resolved,
          profile_budgets: resolved && resolved.budgets,
          profile_narrowed: !allowed_tools.nil?,
          memory: engine,
          memory_owner: engine && memory_owner,
          artifact_store: @adapter.bind_artifact_store(
            tenant: "profile:#{profile_id || 'default'}"
          ),
          artifact_tenant: "profile:#{profile_id || 'default'}",
          transcriber: @transcriber,
          image_reader: @image_reader,
          attachment_spool: @directory.attachment_spool,
          notice: lambda { |context, text|
            @delivery_sink.push(thread_id: context.thread_id, kind: 'request.notice', text:,
                                request_id: context.request_id)
          },
          child_task_runtime: self,
          mcp:,
          routing: @routing,
          harness: @harness.merge(profile_work(resolved, toolbox))
        )
      end

      # The profile's skill and work-turn limits; a skill whose tree changed under its pinned name refuses the session.
      def profile_work(resolved, toolbox)
        work = resolved ? resolved.work : {}
        limits = work.slice(*WORK_LIMITS)
        harness = limits.empty? ? {} : {loop_policy: limits}
        skill = work["skill"]
        skill ? harness.merge(skill: pinned_skill(skill, toolbox)) : harness
      end

      def pinned_skill(skill, toolbox)
        name = skill.fetch("name")
        found = toolbox.skill_identity(name).fetch("tree_digest")
        return name if found == skill.fetch("digest")

        raise Error, "profile skill #{name.inspect} is #{found}, not the pinned #{skill.fetch('digest')}"
      rescue Tamoz::Skills::Error => error
        raise Error, "profile skill #{name.inspect} cannot be loaded: #{error.message}"
      end

      def normalize_routing(routing)
        normalized = routing.to_sym
        return normalized if Session::ROUTINGS.include?(normalized)

        raise ArgumentError, "routing must be one of #{Session::ROUTINGS.join(', ')}"
      end

      def build_adapter(lease_ttl)
        # The memory codec is the default codec PLUS one registration for
        # MemoryRecord. Installing it only when memory is enabled keeps a runtime
        # that never asked for memory byte-identical to what it was before.
        codec = @directory.enabled_sources.include?("memory") ? Memory::Surface.codec : nil
        Tamoz::SQLite::Adapter.new(
          path: @directory.database_path,
          limits: Tamoz::SQLite::Limits.new(lease_ttl:),
          **(codec ? {state_codec: codec} : {})
        )
      end

      def initialize_session_caches
        @sessions = {}
        @profiles = {}
        @retired_mcp_source = nil
        @mcp_retry_at = nil
        # A Monitor, not a Mutex: `build_session` runs under this lock and asks
        # for `profile`, which takes it again. Ruby's Mutex is not reentrant, so
        # that same-thread re-entry would deadlock the worker outright.
        @monitor = Monitor.new
      end

      def persist_child_authority_binding(child, profile_id)
        bound_profile = profile(profile_id)
        binding = {
          'child_id' => child.child_id,
          'parent_profile_id' => String(profile_id),
          'parent_thread_id' => child.parent_thread_id,
          'parent_request_id' => child.parent_request_id,
          'authority_revision' => child.capability_profile.fetch('authority_revision', nil),
          'profile_digest' => bound_profile&.canonical_digest,
          'capabilities' => child.capability_profile.fetch('capabilities', [])
        }.compact
        existing_binding = record(CHILD_BINDINGS, child.child_id)
        if existing_binding && existing_binding != binding
          raise Tamoz::StoreConflictError,
                "child task #{child.child_id.inspect} is already bound to different authority"
        end
        upsert(CHILD_BINDINGS, child.child_id, binding) unless existing_binding
        profile_id
      end

      def child_authority_binding(child)
        binding = durable("child binding #{child.child_id.inspect}") do
          record(CHILD_BINDINGS, child.child_id)
        end
        return binding if binding

        raise Error, "child task #{child.child_id.inspect} has no authority binding"
      end

      def child_profile_for(binding)
        profile_id = binding.fetch('parent_profile_id')
        resolved = load_profile(profile_id)
        expected_digest = binding.fetch('profile_digest', nil)
        return resolved if expected_digest && resolved.canonical_digest == expected_digest

        raise ToolPolicyError, "child authority profile changed after enqueue"
      end

      def reconcile_child_request(child)
        return unless CHILD_ACTIVE_STATUSES.include?(child.status)

        request = checkpoints.fetch_request(
          thread_id: child.child_id,
          request_id: child_request_id(child.child_id)
        )
        if request&.terminal?
          settle_child_request(child, request)
          return child.child_id
        end
        return unless child.status == 'pending'
        return if request

        enqueue_child_request(child)
        child.child_id
      end

      def child_completion_receipt(child_id, view)
        Tamoz::Core.jcs(
          'thread_id' => child_id,
          'checkpoint_id' => view.checkpoint_id,
          'execution_id' => view.execution_id,
          'terminal' => view.terminal,
          'verification' => view.state[:verification],
          'effect_receipts' => view.effect_receipts,
          'artifact_refs' => view.state.fetch(:compactions, []).flat_map do |compaction|
            Array(compaction['artifact_refs'])
          end
        )
      end

      def load_child_task_entry!(child_id)
        entry = @adapter.store.get(CHILD_TASKS, String(child_id))
        return entry if entry && !entry.deleted

        raise Tamoz::StoreConflictError,
              "child task #{child_id.inspect} does not exist"
      end

      def validate_child_transition!(child_id, next_task)
        return if next_task.is_a?(ChildTask) && next_task.child_id == child_id

        raise ArgumentError, "child task transition returned an invalid record"
      end

      def bind_approval_session(profile_id)
        sync_approval_policy
        session_key = "profile:#{profile_id || 'default'}"
        @approval_engine.bind_session(session_key)
        (@bound_approval_sessions ||= Set.new) << session_key
        session_key
      end

      def build_approval_engine
        evidence_symbols = Tamoz::Comms::AuthorityEvidence.members
        policy = Tamoz::Approval::PolicyDocument.load_profile(
          @directory.approval_policy_path,
          @directory.approval_profile,
          evidence_symbols: evidence_symbols
        )
        Tamoz::Approval::Engine.new(
          policy: policy,
          grant_store: @adapter.bind_approval_grant_store,
          decision_log: @adapter.bind_approval_decision_log,
          clock: -> { Time.now },
          evidence_symbols: evidence_symbols
        )
      end

      def session_toolbox(resolved, allowed_tools: nil)
        unless resolved
          return Toolbox.new(root: @directory.workspace_root, allow_changes: false,
                             checks: {}, skills: skills_snapshot)
        end

        Toolbox.new(
          root: resolved.canonical_root,
          allow_changes: resolved.allow_changes?,
          checks: resolved.checks.transform_values { |check| check.fetch("argv") },
          check_safeties: resolved.checks.transform_values { |check| check.fetch("safety").to_sym },
          allowed_tools: enforce_narrowed_tools(resolved, allowed_tools),
          skills: skills_snapshot
        )
      end

      def enforce_narrowed_tools(resolved, allowed_tools)
        return resolved.tools_allowed unless allowed_tools

        unknown = allowed_tools - resolved.tools_allowed
        raise ToolPolicyError, "child capabilities exceed profile tools: #{unknown.join(', ')}" unless unknown.empty?

        allowed_tools
      end

      def child_local_tools(capabilities)
        capabilities.map do |capability|
          name = String(capability)
          unless name.start_with?('local:')
            raise ToolPolicyError, "child capability source is not supported: #{name}"
          end

          name.delete_prefix('local:')
        end.uniq.freeze
      end

      def child_request_id(child_id)
        "child-request:#{child_id}"
      end

      def settle_child_request(child, request)
        view = session_for_child(child).view(thread: child.child_id)
        return settle_child_task(child.child_id, view) if
          view && CHILD_VIEW_TERMINAL_STATUSES.include?(view.status)

        transition_child_task(child.child_id) do |current|
          next current unless CHILD_ACTIVE_STATUSES.include?(current.status)

          receipt = "child request #{request.request_id} terminated #{request.status}"
          request.status == :completed ? current.complete(receipt:) : current.fail(receipt:)
        end
      end
    end
  end
end
