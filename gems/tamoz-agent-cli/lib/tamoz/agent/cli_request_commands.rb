# frozen_string_literal: true

require 'json'
require 'optionparser'
require 'securerandom'

module Tamoz
  module Agent
    # Requests as another program follows them: one request's result, the change feed, and cancel.
    # rubocop:disable Metrics/ModuleLength -- the request verbs share one result, change and cancel document shape
    module CLIRequestCommands
      RESULT_SCHEMA = 'tamoz.request_result.v1'
      CHANGES_SCHEMA = 'tamoz.request_changes.v1'
      CANCEL_SCHEMA = 'tamoz.request_cancel.v1'
      RESULT_DIGEST_DOMAIN = "tamoz.request_result.v1\n"
      RUNNING_STATUSES = %i[claimed running redirecting].freeze
      RESUMING = %i[resume continue].freeze

      def cmd_result(options, argv)
        request_id = nil
        OptionParser.new do |value|
          value.banner = 'Usage: tamoz result THREAD --request ID [--json]'
          accept_json(value, options)
          value.on('--request ID', 'The request to read') { |entry| request_id = entry }
        end.parse!(argv)
        thread_id = argv.shift
        raise OptionParser::MissingArgument, 'THREAD --request ID' unless thread_id && request_id

        with_worker_runtime(options) do |runtime|
          request = runtime.checkpoints.fetch_request(thread_id:, request_id:)
          next refuse_request("no request #{request_id} on thread #{thread_id}") unless request

          document = request_result(runtime, request)
          @out.puts(options[:json] ? JSON.generate(document) : render_request_result(document))
          0
        end
      end

      def queue_changes(options, argv)
        after, limit = change_window(options, argv)
        with_worker_runtime(options) do |runtime|
          changes = runtime.checkpoints.request_changes(after:, limit:).map { |change| change_document(change) }
          document = { 'schema' => CHANGES_SCHEMA, 'changes' => changes,
                       'next' => changes.empty? ? after : changes.last.fetch('cursor') }
          @out.puts(options[:json] ? JSON.generate(document) : render_changes(changes))
          0
        end
      end

      def queue_cancel(options, argv)
        thread_id, request_id = cancel_ids(options, argv)
        with_worker_runtime(options) do |runtime|
          request = runtime.checkpoints.fetch_request(thread_id:, request_id:)
          next refuse_request("no request #{request_id} on thread #{thread_id}") unless request

          target = outcome_request(runtime, request)
          refusal = cancel_refusal(request_state(target), request_id)
          next refuse_request(refusal) if refusal

          cancel_request(runtime, target, json: options[:json])
        end
      end

      private

      def change_window(options, argv)
        after = 0
        limit = 100
        OptionParser.new do |value|
          value.banner = 'Usage: tamoz queue changes [--after CURSOR] [--limit N] [--json]'
          accept_json(value, options)
          value.on('--after CURSOR', Integer, 'Changes after this cursor (default 0)') { |entry| after = entry }
          value.on('--limit N', Integer, 'At most N changes (default 100)') { |entry| limit = entry }
        end.parse!(argv)
        [after, limit]
      end

      def change_document(change)
        { 'cursor' => change.fetch(:change_id), 'thread' => change.fetch(:thread_id),
          'request_id' => change.fetch(:request_id), 'status' => change.fetch(:to_status).to_s,
          'at_ms' => change.fetch(:created_at_ms) }
      end

      def cancel_ids(options, argv)
        request_id = nil
        OptionParser.new do |value|
          value.banner = 'Usage: tamoz queue cancel THREAD --request ID [--json]'
          accept_json(value, options)
          value.on('--request ID', 'The request to cancel') { |entry| request_id = entry }
        end.parse!(argv)
        thread_id = argv.shift
        raise OptionParser::MissingArgument, 'THREAD --request ID' unless thread_id && request_id

        [thread_id, request_id]
      end

      def cancel_refusal(state, request_id)
        return "request #{request_id} has ended" if state == 'ended'
        return "request #{request_id} waits for an approval; deny it with tamoz approve --deny" if state == 'paused'

        nil
      end

      def cancel_request(runtime, request, json:)
        cancel_id = SecureRandom.uuid
        runtime.checkpoints.request_cancellation(
          thread_id: request.thread_id, request_id: cancel_id, target_request_id: request.request_id,
          payload: { 'task' => { 'cancel' => true, 'reason' => 'cancelled_by_user' } }, now: Time.now.utc
        )
        document = { 'schema' => CANCEL_SCHEMA, 'thread' => request.thread_id, 'request_id' => request.request_id,
                     'cancel_request_id' => cancel_id, 'status' => 'requested' }
        @out.puts(json ? JSON.generate(document) : "Cancel requested for #{request.request_id}")
        0
      rescue Tamoz::CheckpointConflictError
        refuse_request("request #{request.request_id} is already stopping")
      end

      def outcome_request(runtime, request)
        return request unless request_state(request) == 'paused'

        later = runtime.checkpoints.request_history(thread_id: request.thread_id)
                       .select { |entry| entry.enqueue_sequence > request.enqueue_sequence }
        resumes = later.take_while { |entry| entry.operation != :turn }
        resumes.reverse.find { |entry| RESUMING.include?(entry.operation) } || request
      end

      def request_result(runtime, request)
        outcome = outcome_request(runtime, request)
        state = request_state(outcome)
        view = %w[ended paused].include?(state) ? checkpoint_view(runtime, outcome) : nil
        session_state = view ? view.state : {}
        verification = session_state[:verification] || {}
        body = {
          'thread' => request.thread_id, 'request_id' => request.request_id, 'state' => state,
          'reason' => state == 'ended' ? end_reason(runtime, [request, outcome], session_state) : nil,
          'answer' => verification['answer'], 'report' => verification['report'],
          'result' => verification['result'], 'usage' => request_usage(request, outcome, session_state),
          'checkpoint_id' => outcome.checkpoint_id
        }
        { 'schema' => RESULT_SCHEMA }.merge(body).merge('digest' => Tamoz::Core.digest(RESULT_DIGEST_DOMAIN, body))
      end

      def request_state(request)
        return 'queued' if request.status == :queued
        return 'running' if RUNNING_STATUSES.include?(request.status)
        return 'paused' if request.status == :completed && request.response&.fetch('graph_status', nil) == 'paused'

        'ended'
      end

      def checkpoint_view(runtime, request)
        return nil unless request.checkpoint_id

        runtime.session_for(request.thread_id).view(thread: request.thread_id, checkpoint_id: request.checkpoint_id)
      end

      def end_reason(runtime, requests, session_state)
        return 'budget_exhausted' if requests.any? do |entry|
          runtime.budget_exhaustion(entry.thread_id, entry.request_id)
        end

        outcome = requests.last
        return outcome.terminal_reason || 'failed' if outcome.status == :failed

        session_state[:terminal_reason] || session_state.dig(:verification, 'terminal_reason') || 'completed'
      end

      def request_usage(request, outcome, session_state)
        totals = TurnUsage.summarize(Array(session_state[:work_trace])).fetch('total')
        totals.merge('tool_calls' => Array(session_state[:work_signatures]).length,
                     'elapsed_ms' => outcome.updated_at_ms - request.created_at_ms)
      end

      def render_request_result(document)
        lines = ["#{document.fetch('request_id')}: #{document.fetch('state')}"]
        lines << "reason: #{document['reason']}" if document['reason']
        lines << document['answer'] if document['answer']
        lines.join("\n")
      end

      def render_changes(changes)
        return 'No changes.' if changes.empty?

        changes.map do |change|
          format('%<cursor>-8d %<thread>-24s %<request>-38s %<status>s',
                 cursor: change.fetch('cursor'), thread: change.fetch('thread'),
                 request: change.fetch('request_id'), status: change.fetch('status'))
        end.join("\n")
      end

      def refuse_request(message)
        @err.puts "tamoz: #{message}"
        1
      end
    end
    # rubocop:enable Metrics/ModuleLength
  end
end
