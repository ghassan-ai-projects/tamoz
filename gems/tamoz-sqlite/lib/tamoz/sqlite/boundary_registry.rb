# frozen_string_literal: true

require "json"

module Tamoz
  module SQLite
    module BoundaryRegistry
      VERSION = 1
      POINTS = %w[
        before_begin after_begin before_sql after_sql before_commit after_commit
      ].freeze
      MAX_OPERATION_BYTES = 128
      MAX_STATEMENT_BYTES = 128

      def self.statement(template, access, max_instances = 1)
        {
          "template" => template.freeze,
          "access" => access.freeze,
          "max_instances" => max_instances
        }.freeze
      end
      private_class_method :statement

      READ = ->(template, maximum = 1) { statement(template, "read", maximum) }
      WRITE = ->(template, maximum = 1) { statement(template, "write", maximum) }

      OPERATIONS = [
        {
          "operation" => "lease.acquire",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("lease.acquire.time"),
            WRITE.call("lease.acquire.thread"),
            READ.call("lease.acquire.thread_state"),
            WRITE.call("lease.acquire.namespace"),
            READ.call("lease.acquire.row"),
            WRITE.call("lease.acquire.update")
          ].freeze
        },
        {
          "operation" => "lease.validate",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("lease.validate.time"),
            READ.call("lease.validate.thread"),
            READ.call("lease.validate.row"),
            WRITE.call("lease.validate.clock")
          ].freeze
        },
        {
          "operation" => "lease.renew",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("lease.renew.time"),
            READ.call("lease.renew.thread"),
            READ.call("lease.renew.row"),
            WRITE.call("lease.renew.update")
          ].freeze
        },
        {
          "operation" => "lease.release",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("lease.release.time"),
            READ.call("lease.release.row"),
            WRITE.call("lease.release.update")
          ].freeze
        },
        {
          "operation" => "request.enqueue",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("request.enqueue.time"),
            WRITE.call("request.enqueue.thread"),
            READ.call("request.enqueue.tombstone"),
            WRITE.call("request.enqueue.namespace"),
            READ.call("request.enqueue.existing"),
            READ.call("request.enqueue.sequence"),
            WRITE.call("request.enqueue.insert"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            WRITE.call("request.enqueue.advance"),
            READ.call("request.enqueue.result")
          ].freeze
        },
        {
          "operation" => "request.claim",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("request.claim.time"),
            READ.call("request.claim.lease.thread"),
            READ.call("request.claim.lease.row"),
            READ.call("request.claim.candidates"),
            READ.call("request.claim.latest_checkpoint"),
            READ.call("request.claim.active_execution"),
            READ.call("request.claim.redirect_target"),
            READ.call("request.claim.cancellation_generation"),
            WRITE.call("request.claim.update"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            WRITE.call("request.terminal_fail"),
            READ.call("request.claim.result")
          ].freeze
        },
        {
          "operation" => "request.recover",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("request.recover.time"),
            READ.call("request.recover.lease.thread"),
            READ.call("request.recover.lease.row"),
            READ.call("request.recover.row"),
            READ.call("request.recover.earlier"),
            READ.call("request.recover.latest_checkpoint"),
            WRITE.call("request.recover.update"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            WRITE.call("request.terminal_fail"),
            READ.call("request.recover.result")
          ].freeze
        },
        {
          "operation" => "request.terminal_fail",
          "phase" => 2,
          # The post-claim backstop's fenced terminal-fail is a drift-net path, not a
          # primary crash-recovery seam: it is boundary-audited (its SQL is
          # capability-listed) but deliberately NOT kill-required, so the scenario
          # kill matrix (which drives every phase-2 kill-required operation) is not
          # forced to cover it. The DR-4 kill matrix covers the claim seams; a
          # future round may promote this operation if the backstop becomes a primary
          # path.
          "kill_required" => false,
          "statements" => [
            READ.call("request.terminal_fail.time"),
            READ.call("request.terminal_fail.lease.thread"),
            READ.call("request.terminal_fail.lease.row"),
            READ.call("request.terminal_fail.row"),
            WRITE.call("request.terminal_fail"),
            READ.call("request.commit.row"),
            WRITE.call("request.commit.update"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            READ.call("request.terminal_fail.result")
          ].freeze
        },
        {
          "operation" => "request.redirect_ready",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("request.redirect_ready.time"),
            READ.call("request.redirect_ready.lease.thread"),
            READ.call("request.redirect_ready.lease.row"),
            READ.call("request.redirect_ready.effects")
          ].freeze
        },
        {
          "operation" => "request.transition",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("request.transition.time"),
            READ.call("request.transition.lease.thread"),
            READ.call("request.transition.lease.row"),
            READ.call("request.commit.row"),
            WRITE.call("request.commit.update"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            READ.call("request.transition.result")
          ].freeze
        },
        {
          "operation" => "checkpoint.append_writes",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("checkpoint.writes.time"),
            READ.call("checkpoint.writes.lease.thread"),
            READ.call("checkpoint.writes.lease.row"),
            READ.call("checkpoint.writes.base"),
            READ.call("checkpoint.writes.existing"),
            WRITE.call("checkpoint.writes.activation"),
            WRITE.call("checkpoint.writes.item.{index}", 65_536),
            READ.call("checkpoint.writes.verify")
          ].freeze
        },
        {
          "operation" => "checkpoint.commit",
          "phase" => 2,
          "kill_required" => true,
          "statements" => [
            READ.call("checkpoint.commit.time"),
            READ.call("checkpoint.commit.lease.thread"),
            READ.call("checkpoint.commit.lease.row"),
            READ.call("checkpoint.commit.head"),
            READ.call("checkpoint.commit.base"),
            WRITE.call("checkpoint.commit.insert"),
            WRITE.call("checkpoint.commit.consume.{index}", 65_536),
            READ.call("request.commit.row"),
            WRITE.call("request.commit.update"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            WRITE.call("checkpoint.commit.advance")
          ].freeze
        },
        {
          "operation" => "checkpoint.prune",
          "phase" => 4,
          "kill_required" => false,
          "statements" => [
            READ.call("checkpoint.prune.time"),
            READ.call("checkpoint.prune.thread"),
            READ.call("checkpoint.prune.exists"),
            READ.call("checkpoint.prune.candidates"),
            WRITE.call("checkpoint.prune.delete", 100_000)
          ].freeze
        },
        {
          "operation" => "checkpoint.latest",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.latest")].freeze
        },
        {
          "operation" => "checkpoint.latest_graph_version",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.latest_graph_version")].freeze
        },
        {
          "operation" => "checkpoint.find",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.find")].freeze
        },
        {
          "operation" => "checkpoint.history",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.history")].freeze
        },
        {
          "operation" => "checkpoint.pending",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.pending.activations")].freeze
        },
        {
          "operation" => "checkpoint.pending_writes",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("checkpoint.pending.writes")].freeze
        },
        {
          "operation" => "request.fetch",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("request.fetch")].freeze
        },
        {
          "operation" => "request.history",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("request.history.select")].freeze
        },
        # The worker's read-only polling and inspection surface. None of these
        # take a lease, write a row, or need a kill probe: they answer "where is
        # there work" and "what does the journal say", which is why `tamoz status`
        # can run against a live runtime without contending with the worker.
        {
          "operation" => "request.pending_threads",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("request.pending_threads.select")].freeze
        },
        {
          "operation" => "request.cancel",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [
            WRITE.call("request.cancel.stamp"),
            READ.call("request.enqueue.time"),
            WRITE.call("request.enqueue.thread"),
            READ.call("request.enqueue.tombstone"),
            WRITE.call("request.enqueue.namespace"),
            READ.call("request.enqueue.existing"),
            READ.call("request.enqueue.sequence"),
            WRITE.call("request.enqueue.insert"),
            READ.call("request.transition.index"),
            WRITE.call("request.transition.insert"),
            WRITE.call("request.change.insert"),
            WRITE.call("request.enqueue.advance"),
            READ.call("request.enqueue.result")
          ].freeze
        },
        {
          "operation" => "request.cancel.requested",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("request.cancel.requested.select")].freeze
        },
        {
          "operation" => "request.cancel.observed",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [WRITE.call("request.cancel.observed.stamp")].freeze
        },
        {
          "operation" => "request.changes",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("request.changes.select")].freeze
        },
        {
          "operation" => "effect.census",
          "phase" => 2,
          "kill_required" => false,
          "statements" => [READ.call("effect.census.select")].freeze
        }
      ].map(&:freeze).freeze

      OPERATION_INDEX = OPERATIONS.to_h do |entry|
        [entry.fetch("operation"), entry]
      end.freeze

      DOCUMENT = {
        "registry_version" => VERSION,
        "operations" => OPERATIONS
      }.freeze

      module_function

      def document
        DOCUMENT
      end

      def digest
        @digest ||= Wire.digest(
          canonical_json(DOCUMENT),
          domain: "tamoz.sqlite.boundary_registry"
        )
      end

      def operation(name)
        OPERATION_INDEX[name]
      end

      def phase_operations(phase:, kill_required: nil)
        OPERATIONS.select do |entry|
          entry.fetch("phase") == phase &&
            (kill_required.nil? ||
             entry.fetch("kill_required") == kill_required)
        end.freeze
      end

      def resolve_statement(operation_name, statement_name)
        entry = operation(operation_name)
        return nil unless entry && statement_name.is_a?(String)

        entry.fetch("statements").each do |statement|
          match = match_template(
            statement.fetch("template"),
            statement_name,
            statement.fetch("max_instances")
          )
          return statement.merge("instance" => match).freeze unless match.nil?
        end
        nil
      end

      def validate_hook!(point, metadata)
        point_name = assert_point(point)
        assert_envelope(metadata)
        operation_name = assert_operation(metadata)
        assert_attempt(metadata.fetch("attempt"))
        assert_binding(
          kind: metadata.fetch("kind"),
          point_name: point_name,
          operation_name: operation_name,
          statement_name: metadata.fetch("statement")
        )
        true
      end

      def assert_point(point)
        point_name = point.to_s
        unless POINTS.include?(point_name)
          raise ConfigurationError, "unknown SQLite hook point #{point.inspect}"
        end
        point_name
      end

      def assert_envelope(metadata)
        expected_keys = %w[attempt hook_version kind operation statement]
        unless metadata.is_a?(Hash) &&
               metadata.length == expected_keys.length &&
               expected_keys.all? { |key| metadata.key?(key) }
          raise ConfigurationError, "SQLite hook metadata shape is invalid"
        end
        return if metadata.fetch("hook_version") == VERSION

        raise ConfigurationError, "SQLite hook metadata version is invalid"
      end

      def assert_operation(metadata)
        operation_name = bounded_identifier(
          metadata.fetch("operation"),
          name: "SQLite hook operation",
          maximum: MAX_OPERATION_BYTES
        )
        unless operation(operation_name)
          raise ConfigurationError,
                "SQLite hook operation is absent from the boundary registry"
        end
        operation_name
      end

      def assert_attempt(attempt)
        return if attempt.nil? || (attempt.is_a?(Integer) && attempt.positive?)

        raise ConfigurationError, "SQLite hook attempt is invalid"
      end

      def assert_binding(kind:, point_name:, operation_name:, statement_name:)
        case kind
        when "transaction"
          assert_transaction_binding(point_name, statement_name)
        when "statement"
          assert_statement_binding(
            operation_name: operation_name,
            point_name: point_name,
            statement_name: statement_name
          )
        else
          raise ConfigurationError, "SQLite hook kind is invalid"
        end
      end

      def assert_transaction_binding(point_name, statement_name)
        return if statement_name.nil? &&
                  %w[before_begin after_begin before_commit after_commit].include?(point_name)

        raise ConfigurationError, "transaction hook metadata is inconsistent"
      end

      def assert_statement_binding(operation_name:, point_name:, statement_name:)
        unless %w[before_sql after_sql].include?(point_name)
          raise ConfigurationError, "statement hook point is inconsistent"
        end
        normalized = bounded_identifier(
          statement_name,
          name: "SQLite hook statement",
          maximum: MAX_STATEMENT_BYTES
        )
        return if resolve_statement(operation_name, normalized)

        raise ConfigurationError,
              "SQLite statement is absent from its operation registry"
      end
      private_class_method(
        :assert_point, :assert_envelope, :assert_operation, :assert_attempt,
        :assert_binding, :assert_transaction_binding, :assert_statement_binding
      )

      def canonical_json(value)
        JSON.generate(canonicalize(value))
      end
      private_class_method :canonical_json

      private_class_method def canonicalize(value)
        case value
        when Hash
          value.keys.sort.to_h { |key| [key, canonicalize(value.fetch(key))] }
        when Array
          value.map { |entry| canonicalize(entry) }
        else
          value
        end
      end

      def match_template(template, value, maximum)
        return 0 if template == value
        return nil unless template.include?("{index}")

        prefix, suffix = template.split("{index}", 2)
        return nil unless value.start_with?(prefix) && value.end_with?(suffix)

        width = value.bytesize - prefix.bytesize - suffix.bytesize
        return nil unless width.positive?

        encoded = value.byteslice(prefix.bytesize, width)
        return nil unless encoded.match?(/\A(?:0|[1-9][0-9]*)\z/)

        index = Integer(encoded, 10)
        index < maximum ? index : nil
      end
      private_class_method :match_template

      def bounded_identifier(value, name:, maximum:)
        unless value.is_a?(String) && value.valid_encoding? &&
               !value.empty? && value.bytesize <= maximum &&
               value.match?(/\A[a-z0-9][a-z0-9._-]*\z/)
          raise ConfigurationError, "#{name} is invalid"
        end

        value
      end
      private_class_method :bounded_identifier

      private_constant :READ, :WRITE, :OPERATION_INDEX, :DOCUMENT
    end

    private_constant :BoundaryRegistry
  end
end
