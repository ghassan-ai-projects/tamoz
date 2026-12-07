# frozen_string_literal: true

module Tamoz
  module SQLite
    # The cancel stamp on a request: set by a chat /cancel or `tamoz queue cancel`, watched by the worker, and
    # marked observed by the run that consumed it.
    class RequestCancellations
      def initialize(store, enqueuer:)
        @store = store
        @enqueuer = enqueuer
        freeze
      end

      # The stamp and the cancel request commit in ONE transaction, so a rollback leaves neither.
      def request_cancellation(thread_id:, request_id:, target_request_id:, payload:, now:)
        input = @enqueuer.build_input(thread_id:, request_id:, operation: :redirect, payload:, namespace: [],
                                      delivery: :redirect)
        adapter.__send__(:transaction, operation: 'request.cancel') do |tx|
          stamp!(tx, input, target_request_id, now)
          @enqueuer.enqueue_request_in_transaction!(tx, input:)
        end
        :requested
      end

      def cancellation_requested?(thread_id:, request_id:)
        adapter.__send__(:read, operation: 'request.cancel.requested') do |tx|
          !tx.first('request.cancel.requested.select', <<~SQL, [thread_id, request_id]).nil?
            SELECT 1 FROM tamoz_requests
            WHERE thread_id = ? AND namespace = '[]' AND request_id = ? AND cancellation_requested_at_ms IS NOT NULL
          SQL
        end
      end

      def mark_cancellation_observed(thread_id:, now:)
        adapter.__send__(:transaction, operation: 'request.cancel.observed') do |tx|
          tx.execute('request.cancel.observed.stamp', <<~SQL, [milliseconds(now), thread_id])
            UPDATE tamoz_requests SET cancellation_observed_at_ms = ?
            WHERE thread_id = ? AND namespace = '[]' AND cancellation_requested_at_ms IS NOT NULL
              AND cancellation_observed_at_ms IS NULL
          SQL
        end
        :observed
      end

      private

      def stamp!(tx, input, target_request_id, now) # rubocop:disable Naming/MethodParameterName -- audit pins tx
        tx.execute('request.cancel.stamp',
                   <<~SQL, [milliseconds(now), input.thread, input.encoded_namespace, target_request_id])
                     UPDATE tamoz_requests SET cancellation_requested_at_ms = ?
                     WHERE thread_id = ? AND namespace = ? AND request_id = ? AND cancellation_requested_at_ms IS NULL
                   SQL
        raise Tamoz::CheckpointConflictError, 'the cancellation target does not exist or is already stopping' unless
          tx.changes == 1
      end

      def milliseconds(now)
        raise ArgumentError, 'now must be a Time' unless now.is_a?(Time)

        (now.getutc.to_r * 1000).to_i
      end

      def adapter = @store.adapter
    end
  end
end
