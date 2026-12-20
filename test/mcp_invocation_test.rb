# frozen_string_literal: true

require_relative "test_helper"
require_relative 'support/process_group_probe'

class McpInvocationTest < Minitest::Test
  include ProcessGroupProbe

  ServerConfig = Tamoz::Mcp::ServerConfig
  Budgets = ServerConfig::Budgets
  Catalog = Tamoz::Mcp::Catalog
  Supervisor = Tamoz::Mcp::Supervisor
  Invocation = Tamoz::Mcp::Invocation
  Elicitation = Tamoz::Mcp::Elicitation
  Descriptor = Invocation::Descriptor

  SERVER_SCRIPT = ROOT.join("script", "mcp_test_server").to_s
  BASE_ENV_ALLOWLIST = %w[
    PATH HOME LANG LC_ALL TMPDIR GEM_HOME GEM_PATH RUBYLIB
  ].freeze
  FLAG_NAMES = %w[
    MCP_TEST_SERVER_MALFORMED_FRAMES MCP_TEST_SERVER_MALFORMED_MID_CALL
    MCP_TEST_SERVER_EXIT_MID_CALL
    MCP_TEST_SERVER_OVERSIZE_OUTPUT MCP_TEST_SERVER_EXTRA_TOOLS
    MCP_TEST_SERVER_LONG_DESCRIPTION MCP_TEST_SERVER_PROTOCOL_VERSION
    MCP_TEST_SERVER_GRANDCHILD
  ].freeze

  # SDK-shaped client that stands in for server behavior the real test server
  # cannot produce deterministically (JSON-RPC errors, isError results, mid-call
  # malformed frames, structured content, MRTR completion). Only the client is
  # faked — the supervisor, config, snapshot, and digests are real.
  class FakeMrtrClient < MCP::Client
    attr_reader :calls

    def initialize(responses: [])
      @responses = responses
      @calls = []
      super(transport: Object.new)
    end

    def connect(client_info: nil, protocol_version: nil, capabilities: {})
      { "protocolVersion" => protocol_version || "2026-07-28" }
    end

    def call_tool(name: nil, tool: nil, arguments: nil, **)
      @calls << { method: "tools/call", name: name, arguments: arguments }
      next_response
    end

    def request(method:, params: nil, meta: nil, cancellation: nil)
      @calls << { method: method, params: params }
      next_response
    end

    private

    def next_response
      item = @responses.shift
      raise item if item.is_a?(Exception)
      # Mirror the SDK client's request pipeline: an "error" member is raised
      # as a ServerError before any result-shape handling.
      if item.is_a?(Hash) && item["error"].is_a?(Hash)
        raise MCP::Client::ServerError.new(
          item["error"]["message"].to_s,
          code: item["error"]["code"],
          data: item["error"]["data"]
        )
      end

      item
    end
  end

  def setup
    @dir = Dir.mktmpdir("tamoz-mcp-invocation")
    @saved_flags = ENV.to_h.slice(*FLAG_NAMES)
  end

  def teardown
    FLAG_NAMES.each { |name| ENV.delete(name) }
    @saved_flags.each { |name, value| ENV[name] = value }
    FileUtils.remove_entry(@dir)
  end

  def build_config(overrides = {})
    ServerConfig.new(
      **{
        server_id: "test-server",
        transport: :stdio,
        command: RbConfig.ruby,
        arguments: [SERVER_SCRIPT, File.join(@dir, "answer.txt")],
        working_directory: @dir,
        env_allowlist: BASE_ENV_ALLOWLIST + FLAG_NAMES
      }.merge(overrides)
    )
  end

  # Compiles the real catalog (snapshot) and returns a fresh supervisor for the
  # calls, mirroring how a session pins a catalog and then drives calls through
  # its own supervised client.
  def setup_environment(overrides = {}, flags = {})
    flags.each { |name, value| ENV[name] = value }
    config = build_config(overrides)
    snapshot = Catalog.compile(config)
    supervisor = Supervisor.new(config)
    [config, snapshot, supervisor]
  end

  def descriptor_for(snapshot, name, effect_class: :unknown_effects, output_schema: nil)
    entry = snapshot.entries.find { |candidate| candidate.name == name }
    Invocation.descriptor_for(entry, snapshot: snapshot, effect_class: effect_class, output_schema: output_schema)
  end

  def test_success_attributes_every_content_block_and_returns_text
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    outcome = Invocation.call(descriptor, { "value" => "hello" }, snapshot: snapshot, supervisor: supervisor)

    assert_equal :succeeded, outcome.status
    observation = outcome.observation
    assert_equal "test-server", observation.server_id
    assert_equal "hello", observation.text
    assert observation.attributed?
    refute_empty observation.content_blocks
    assert_equal ["remote content from server test-server"],
                 observation.content_blocks.map { |block| block.fetch("attribution") }.uniq
    refute observation.truncated
    assert_match(/\Asha256:[0-9a-f]{64}\z/, outcome.effect_key)
    assert_equal 0, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  def test_effect_key_is_deterministic_and_argument_sensitive
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    first = Invocation.effect_key(descriptor, { "value" => "a" })
    second = Invocation.effect_key(descriptor, { "value" => "a" })
    different = Invocation.effect_key(descriptor, { "value" => "b" })

    assert_equal first, second
    refute_equal first, different
  ensure
    supervisor&.close
  end

  def test_output_is_bounded_to_budget_and_marked_truncated
    config, snapshot, supervisor = setup_environment(budgets: Budgets.new(max_output_bytes: 512))
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    outcome = Invocation.call(descriptor, { "value" => "y" * 2000 }, snapshot: snapshot, supervisor: supervisor)

    assert_equal :succeeded, outcome.status
    assert outcome.observation.truncated
    assert_operator outcome.observation.text.bytesize, :<=, 512
  ensure
    supervisor&.close
  end

  def test_output_control_characters_are_stripped
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    outcome = Invocation.call(descriptor, { "value" => "a\x00b\x07c" }, snapshot: snapshot, supervisor: supervisor)

    assert_equal :succeeded, outcome.status
    refute_match(/[\x00-\x1f\x7f]/, outcome.observation.text)
    assert_equal "a b c", outcome.observation.text
    assert_predicate outcome.observation.text, :valid_encoding?
  ensure
    supervisor&.close
  end

  # A single text block is self-attributing (its content stays bare, pinned by
  # the held-out probes); a multi-block text join would lose which block came
  # from where, so every block in it is prefixed with the attribution line.
  def test_multi_block_text_join_carries_per_block_attribution
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    fake = FakeMrtrClient.new(responses: [
      { "result" => { "content" => [
        { "type" => "text", "text" => "first" },
        { "type" => "text", "text" => "second" }
      ] } }
    ])

    outcome = Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                              client_factory: ->(_sup) { fake })

    attribution = "remote content from server test-server"
    assert_equal "#{attribution}: first\n#{attribution}: second", outcome.observation.text
    assert outcome.observation.attributed?
  ensure
    supervisor&.close
  end

  def test_many_small_text_blocks_cannot_push_the_text_past_the_output_budget
    _config, snapshot, supervisor = setup_environment(budgets: Budgets.new(max_output_bytes: 514))
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    blocks = Array.new(200) { { "type" => "text", "text" => "\u00e9" } }
    fake = FakeMrtrClient.new(responses: [{ "result" => { "content" => blocks } }])

    outcome = Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                              client_factory: ->(_sup) { fake })

    assert_operator outcome.observation.text.bytesize, :<=, 514
    assert outcome.observation.text.start_with?("remote content from server test-server: \u00e9")
    assert outcome.observation.truncated
    assert_predicate outcome.observation.text, :valid_encoding?
  ensure
    supervisor&.close
  end

  # --- argument validation: no I/O on repairable failures ---------------------

  def test_unknown_property_is_rejected_with_no_io
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "value" => "x", "extra" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end

    assert error.repairable?
    assert_equal "mcp_arguments", error.category
    assert_equal false, supervisor.started?, "no server process may be spawned"
  ensure
    supervisor&.close
  end

  def test_missing_required_argument_is_rejected_with_no_io
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, {}, snapshot: snapshot, supervisor: supervisor)
    end

    assert error.repairable?
    assert_match(/value/, error.message)
    assert_equal false, supervisor.started?
  ensure
    supervisor&.close
  end

  def test_over_depth_arguments_are_rejected_with_no_io
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    deep = "leaf"
    105.times { deep = { "nested" => deep } }

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "value" => deep }, snapshot: snapshot, supervisor: supervisor)
    end

    assert error.repairable?
    assert_match(/nesting/, error.message)
    assert_equal false, supervisor.started?
  ensure
    supervisor&.close
  end

  def test_non_hash_arguments_are_rejected_with_no_io
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, ["not", "an", "object"], snapshot: snapshot, supervisor: supervisor)
    end

    assert error.repairable?
    assert_equal false, supervisor.started?
  ensure
    supervisor&.close
  end

  def test_argument_keys_that_collide_after_unicode_normalization_are_a_repairable_argument_error
    open_tool = Descriptor.new(
      id: "mcp:test-server/open", name: "open", source_id: "test-server",
      definition_digest: "sha256:#{"0" * 64}", input_schema: { "type" => "object" },
      output_schema: nil, effect_class: :unknown_effects, protocol_profile: nil
    )

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.validate_arguments(open_tool, { "\u00e9" => 1, "e\u0301" => 2 })
    end

    assert error.repairable?
    assert_match(/collide/, error.message)
    distinct = { "\u00e9" => 1, "e" => 2 }
    assert_equal distinct, Invocation.validate_arguments(open_tool, distinct)
  end

  # --- pinned digest gate: stops before ANY I/O -------------------------------

  def test_definition_digest_mismatch_stops_before_any_io
    _config, snapshot, supervisor = setup_environment
    entry = snapshot.entries.find { |candidate| candidate.name == "echo_constant" }
    descriptor = Invocation.descriptor_for(entry, snapshot: snapshot, effect_class: :read_only)
    tampered = Descriptor.new(
      id: descriptor.id,
      name: descriptor.name,
      source_id: descriptor.source_id,
      definition_digest: "sha256:#{"0" * 64}",
      input_schema: descriptor.input_schema,
      output_schema: nil,
      effect_class: :read_only,
      protocol_profile: "2026-07-28"
    )
    factory = lambda do |_supervisor|
      raise "the client must never be built when the pinned digest does not match"
    end

    error = assert_raises(Tamoz::Mcp::CatalogSnapshotUnavailableError) do
      Invocation.call(tampered, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor, client_factory: factory)
    end

    assert_equal "mcp_catalog_snapshot_unavailable", error.category
    assert_equal false, supervisor.started?
  ensure
    supervisor&.close
  end

  def test_descriptor_for_builds_source_qualified_id_and_pinned_digest
    _config, snapshot, supervisor = setup_environment
    entry = snapshot.entries.find { |candidate| candidate.name == "set_answer" }

    descriptor = Invocation.descriptor_for(entry, snapshot: snapshot, effect_class: :unknown_effects)

    assert_equal "mcp:test-server/set_answer", descriptor.id
    assert_equal "set_answer", descriptor.name
    assert_equal "test-server", descriptor.source_id
    assert_equal entry.definition_digest, descriptor.definition_digest
    assert_equal "2026-07-28", descriptor.protocol_profile
    assert_predicate descriptor, :frozen?
    refute descriptor.read_only?
  ensure
    supervisor&.close
  end

  # Row: JSON-RPC invalid params / schema validation failure → ToolArgumentError
  def test_json_rpc_error_is_repairable_with_remote_error_prefix
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    fake = FakeMrtrClient.new(responses: [
      { "error" => { "code" => -32602, "message" => "invalid params" } }
    ])

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_sup) { fake })
    end

    assert_match(/\Amcp_remote_error:/, error.message)
    assert_match(/-32602/, error.message)
    assert error.repairable?
    assert_equal 0, supervisor.consecutive_failures, "remote errors are not transport failures"
  ensure
    supervisor&.close
  end

  # Row: server-declared tool error result → ToolArgumentError with mcp_remote_error:
  def test_server_declared_tool_error_is_repairable_with_remote_error_prefix
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    fake = FakeMrtrClient.new(responses: [
      { "result" => { "content" => [{ "type" => "text", "text" => "boom" }], "isError" => true } }
    ])

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_sup) { fake })
    end

    assert_match(/\Amcp_remote_error:/, error.message)
    assert error.repairable?
    assert_equal 0, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  # Row: timeout before the request was sent → ToolArgumentError (mcp_unavailable:),
  # provably no effect.
  def test_timeout_before_send_is_repairable_unavailable
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "sleep_ms")
    MCP::Client.new(transport: supervisor).connect
    Process.kill("KILL", -supervisor.pid)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
    sleep 0.02 while group_alive?(supervisor.pid) && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline

    error = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end

    assert_match(/\Amcp_unavailable:/, error.message)
    assert error.repairable?
    assert_equal 1, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  # Row: timeout/crash/disconnect after send with non-idempotent effect_class →
  # propagates with the effect marked :unknown (never guess).
  def test_timeout_after_send_with_non_idempotent_effect_propagates_unknown
    config, snapshot, supervisor = setup_environment(budgets: Budgets.new(request_timeout: 0.5))
    descriptor = descriptor_for(snapshot, "sleep_ms")

    error = assert_raises(Tamoz::Mcp::AmbiguousOutcomeError) do
      Invocation.call(descriptor, { "ms" => 5_000 }, snapshot: snapshot, supervisor: supervisor)
    end

    assert_equal "mcp_effect_unknown", error.category
    assert_equal false, error.retryable?
    assert_match(/effect is unknown/, error.message)
    assert_equal 1, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  def test_crash_mid_call_with_non_idempotent_effect_propagates_unknown
    config, snapshot, supervisor = setup_environment({}, "MCP_TEST_SERVER_EXIT_MID_CALL" => "1")
    descriptor = descriptor_for(snapshot, "sleep_ms")

    error = assert_raises(Tamoz::Mcp::AmbiguousOutcomeError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end

    assert_equal "mcp_effect_unknown", error.category
    assert_match(/request to mcp:test-server\/sleep_ms was sent/, error.message)
    assert_equal 1, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  # Concurrent callers (research children reading pages at once) share one stdio pipe: each must get its own answer.
  def test_concurrent_calls_to_one_server_each_get_their_own_answer
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    texts = Array.new(6) do |index|
      Thread.new do
        Invocation.call(descriptor, { "value" => "v#{index}" }, snapshot: snapshot, supervisor: supervisor)
                  .observation.text
      end
    end.map(&:value)

    assert_equal Array.new(6) { |index| "v#{index}" }, texts
  ensure
    supervisor&.close
  end

  # A call that times out restarts the server; another caller's call must not lose its pipe mid-read.
  def test_a_timeout_restart_does_not_break_another_callers_call
    config, snapshot, = setup_environment(budgets: Budgets.new(request_timeout: 0.5))
    supervisor = Supervisor.new(config, retry_budget: 1, base_backoff: 0.01)
    slow = descriptor_for(snapshot, "sleep_ms", effect_class: :read_only)
    echo = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    started = Queue.new
    client = signaled_client(supervisor, started)

    timed_out = Thread.new do
      Invocation.call(slow, { "ms" => 2_000 }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_) { client })
    rescue Tamoz::Mcp::UnavailableError => e
      e
    end
    assert started.pop(timeout: 10), 'the slow client did not reach its call boundary'
    answered = Invocation.call(echo, { "value" => "still here" }, snapshot: snapshot, supervisor: supervisor)

    assert_instance_of Tamoz::Mcp::UnavailableError, timed_out.value
    assert_equal "still here", answered.observation.text
  ensure
    timed_out&.join(5)
    supervisor&.close
  end

  def test_the_transport_read_timeout_is_typed_as_a_timeout
    _config, _snapshot, supervisor = setup_environment(budgets: Budgets.new(request_timeout: 0.5))
    client = MCP::Client.new(transport: supervisor)
    client.connect

    assert_raises(Tamoz::Mcp::ReadTimeoutError) { client.call_tool(name: "sleep_ms", arguments: { "ms" => 700 }) }
  ensure
    supervisor&.close
  end

  def test_a_transport_read_timeout_restarts_the_server_like_the_call_deadline
    config, snapshot, = setup_environment
    supervisor = Supervisor.new(config, base_backoff: 0.01)
    descriptor = descriptor_for(snapshot, "sleep_ms")
    client = FakeMrtrClient.new(responses: [Tamoz::Mcp::ReadTimeoutError.new])
    supervisor.start
    stale_pid = supervisor.pid

    assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor,
                                                 client_factory: ->(_) { client })
    end

    assert_equal :timeout, supervisor.last_failure_kind
    refute_equal stale_pid, supervisor.pid, "the server that still owes the timed-out answer was replaced"
  ensure
    supervisor&.close
  end

  def signaled_client(supervisor, started)
    client = MCP::Client.new(transport: supervisor)
    client.singleton_class.prepend(Module.new do
      define_method(:call_tool) do |**arguments|
        started << true
        super(**arguments)
      end
    end)
    client
  end

  # Row: same as above with effect_class :read_only → typed unavailable, retryable
  # by the caller.
  def test_timeout_after_send_with_read_only_effect_is_typed_unavailable_and_retryable
    config, snapshot, supervisor = setup_environment(budgets: Budgets.new(request_timeout: 0.5))
    descriptor = descriptor_for(snapshot, "sleep_ms", effect_class: :read_only)
    supervisor_without_retry = Supervisor.new(config, retry_budget: 0)

    error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "ms" => 5_000 }, snapshot: snapshot, supervisor: supervisor_without_retry)
    end

    assert error.retryable?
    assert_equal "mcp_unavailable", error.category
    assert_match(/\Amcp_unavailable:/, error.message)
    assert_match(/read-only/, error.message)
    assert_equal 1, supervisor_without_retry.consecutive_failures
  ensure
    supervisor_without_retry&.close
    supervisor&.close
  end

  # Row: wire/protocol corruption → ToolPolicyError; the circuit counts it.
  def test_wire_corruption_is_terminal_policy_error_and_counts_toward_the_circuit
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    fake = FakeMrtrClient.new(responses: [
      MCP::Client::RequestHandlerError.new(
        "Failed to parse server response",
        { method: "tools/call" },
        error_type: :internal_error,
        original_error: JSON::ParserError.new("unexpected token")
      )
    ])

    error = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_sup) { fake })
    end

    assert_equal "mcp_protocol", error.category
    assert_equal false, error.repairable?
    assert_equal 1, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  # Row: connect-phase corruption (malformed frame during the initialize
  # handshake) → terminal ToolPolicyError on the REAL wire. The flag's frame is
  # now emitted before every initialize, so a follow-up call is terminal too: a
  # corrupt server can never become a retryable value the planner iterates on.
  def test_connect_phase_wire_corruption_is_terminal_on_the_real_wire_and_cannot_be_iterated
    config = build_config
    snapshot = Catalog.compile(config)
    ENV["MCP_TEST_SERVER_MALFORMED_FRAMES"] = "1"
    supervisor = Supervisor.new(config)
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end

    assert_match(/\Amcp_wire:/, error.message)
    assert_equal "mcp_protocol", error.category
    assert_equal false, error.repairable?
    assert_equal 1, supervisor.consecutive_failures, "the circuit still counts the failure"
    assert_equal :corruption, supervisor.last_failure_kind

    # A follow-up call is also terminal: the planner cannot iterate on this server.
    second = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/\Amcp_wire:/, second.message)
    assert_equal false, second.repairable?
    assert_equal 2, supervisor.consecutive_failures
    refute supervisor.open?, "two failures stay below the default threshold of three"

    # Three corrupt handshakes open the circuit; the fourth call is still typed
    # unavailable — never a retryable iteration on the corrupt server.
    assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end
    assert supervisor.open?
    open_error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/circuit is open/, open_error.message)
  ensure
    supervisor&.close
  end

  # Row: mid-session corruption → ToolPolicyError on the REAL wire. The test
  # server's mid-call mode emits a non-JSON frame before every echo_constant
  # result, so the client meets it while reading the tools/call response.
  def test_mid_call_wire_corruption_is_terminal_on_the_real_wire
    config = build_config
    snapshot = Catalog.compile(config)
    ENV["MCP_TEST_SERVER_MALFORMED_MID_CALL"] = "1"
    supervisor = Supervisor.new(config)
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end

    assert_match(/\Amcp_wire:/, error.message)
    assert_equal "mcp_protocol", error.category
    assert_equal false, error.repairable?
    assert_equal 1, supervisor.consecutive_failures
    assert_equal :corruption, supervisor.last_failure_kind

    # The corruption is persistent: a follow-up call is also terminal.
    second = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/\Amcp_wire:/, second.message)
    assert_equal 2, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  def test_transport_failures_surface_bounded_scrubbed_stderr_as_typed_metadata
    # Compile against the healthy server so the pinned snapshot matches the
    # descriptor; the CALL runs against a child that only writes stderr.
    healthy = build_config
    snapshot = Catalog.compile(healthy)

    noisy = File.join(@dir, "noisy.rb")
    File.write(noisy, "STDERR.write(\"boom\\x00\\x07 secret-token-xyz\")\nSTDERR.flush\nsleep 5\n")
    noisy_config = ServerConfig.new(
      server_id: "test-server",
      transport: :stdio,
      command: RbConfig.ruby,
      arguments: [noisy],
      working_directory: @dir,
      env_allowlist: BASE_ENV_ALLOWLIST,
      budgets: Budgets.new(stderr_bytes: 64, connect_timeout: 1.0)
    )
    supervisor = Supervisor.new(noisy_config)
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end

    refute_nil error.stderr_tail, "the typed error must carry the stderr metadata"
    assert_operator error.stderr_tail.bytesize, :<=, 64
    refute_match(/[\x00-\x1f\x7f]/, error.stderr_tail)
    assert_includes error.stderr_tail, "boom"
    assert_equal 1, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  # Row: malformed result shape on the wire → ToolPolicyError.
  def test_result_without_content_array_is_protocol_violation
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    fake = FakeMrtrClient.new(responses: [{ "result" => { "noContent" => true } }])

    error = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_sup) { fake })
    end

    assert_equal "mcp_protocol", error.category
  ensure
    supervisor&.close
  end

  # --- output flood (real 8 MiB server response) -------------------------------

  def test_output_flood_is_bounded_typed_and_counts_toward_the_circuit
    config, snapshot, supervisor = setup_environment({}, "MCP_TEST_SERVER_OVERSIZE_OUTPUT" => "1")
    flood_supervisor = Supervisor.new(config, retry_budget: 0)
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)

    error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: flood_supervisor)
    end

    assert error.retryable?
    assert_equal "mcp_unavailable", error.category
    assert_equal 1, flood_supervisor.consecutive_failures, "output-limit violations open the circuit counter"
  ensure
    flood_supervisor&.close
    supervisor&.close
  end

  # --- structured content against the declared output schema -------------------

  def test_structured_content_is_validated_against_declared_output_schema
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(
      snapshot, "echo_constant", effect_class: :read_only,
      output_schema: {
        "type" => "object",
        "properties" => { "result" => { "type" => "integer" } },
        "required" => ["result"],
        "additionalProperties" => false
      }
    )
    fake = FakeMrtrClient.new(responses: [
      { "result" => {
        "content" => [{ "type" => "text", "text" => "ok" }],
        "structuredContent" => { "result" => "not-an-integer" }
      } }
    ])

    error = assert_raises(Tamoz::Mcp::ToolPolicyError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                      client_factory: ->(_sup) { fake })
    end

    assert_equal "mcp_protocol", error.category
    assert_match(/output schema/, error.message)
  ensure
    supervisor&.close
  end

  def test_valid_structured_content_is_attributed_and_returned
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(
      snapshot, "echo_constant", effect_class: :read_only,
      output_schema: {
        "type" => "object",
        "properties" => { "result" => { "type" => "integer" } },
        "required" => ["result"],
        "additionalProperties" => false
      }
    )
    fake = FakeMrtrClient.new(responses: [
      { "result" => {
        "content" => [{ "type" => "text", "text" => "ok" }],
        "structuredContent" => { "result" => 42 }
      } }
    ])

    outcome = Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor,
                              client_factory: ->(_sup) { fake })

    assert_equal :succeeded, outcome.status
    assert_equal({ "result" => 42 }, outcome.observation.structured_content)
    assert outcome.observation.attributed?
  ensure
    supervisor&.close
  end

  def test_input_required_becomes_durable_interrupt_descriptor_never_a_tool_error
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "needs_input")

    outcome = Invocation.call(descriptor, {}, snapshot: snapshot, supervisor: supervisor)

    assert_equal :interrupt, outcome.status
    interrupt = outcome.interrupt
    assert_equal "mcp_elicitation", interrupt["kind"]
    assert_equal "test-server", interrupt["server_id"]
    assert_equal descriptor.id, interrupt["capability"]
    assert_equal descriptor.definition_digest, interrupt["definition_digest"]
    assert_equal outcome.effect_key, interrupt["effect_key"]
    assert_equal 1, interrupt["fields"].length
    field = interrupt["fields"].first
    assert_equal "elicit-1", field["id"]
    assert_equal "Which value should be used?", field["message"]
    assert_equal "string", field["schema"]["properties"]["value"]["type"]
    assert_equal "tamoz-test-state", interrupt["request_state"]
    refute interrupt.key?("url")
    assert_predicate interrupt, :frozen?
    assert_equal 0, supervisor.consecutive_failures, "elicitation is not a transport failure"
  ensure
    supervisor&.close
  end

  def test_headless_runs_deny_elicitation_with_typed_value
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "needs_input")

    outcome = Invocation.call(descriptor, {}, snapshot: snapshot, supervisor: supervisor, headless: true)

    assert_equal :denied, outcome.status
    denial = outcome.denial
    assert_equal "mcp_elicitation_denied", denial["kind"]
    assert_equal false, denial["consent"]
    assert_equal "test-server", denial["server_id"]
    assert_nil outcome.interrupt
    assert_equal 0, supervisor.consecutive_failures
  ensure
    supervisor&.close
  end

  def test_circuit_opens_after_threshold_and_fails_typed_until_caller_resets
    _config, snapshot, supervisor = setup_environment({}, "MCP_TEST_SERVER_EXIT_MID_CALL" => "1")
    descriptor = descriptor_for(snapshot, "sleep_ms")

    error1 = assert_raises(Tamoz::Mcp::AmbiguousOutcomeError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_equal 1, supervisor.consecutive_failures
    assert_equal :degraded, supervisor.state

    error2 = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/\Amcp_unavailable:/, error2.message)
    assert_equal 2, supervisor.consecutive_failures

    error3 = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/\Amcp_unavailable:/, error3.message)
    assert_equal 3, supervisor.consecutive_failures
    assert supervisor.open?
    assert_equal :open, supervisor.state

    # While open every call fails typed-unavailable before any client is built.
    factory = lambda do |_supervisor|
      raise "no client may be built while the circuit is open"
    end
    error4 = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor, client_factory: factory)
    end
    assert error4.retryable?
    assert_equal "mcp_unavailable", error4.category
    assert_match(/circuit is open/, error4.message)

    supervisor.reset(evidence: { "actor" => "operator", "command_digest" => "sha256:reset-1" })
    refute supervisor.open?
    assert_equal 0, supervisor.consecutive_failures
    evidence = supervisor.reset_evidence
    assert_equal "server", evidence["scope"]
    assert_equal "test-server", evidence["server_id"]
    assert_match(/\Asha256:[0-9a-f]{64}\z/, evidence["conditions_digest"])
    assert_equal "sha256:reset-1", evidence["command_digest"]

    error5 = assert_raises(Tamoz::Mcp::ToolArgumentError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_match(/\Amcp_unavailable:/, error5.message)
    refute supervisor.open?
  ensure
    supervisor&.close
  end

  def test_a_successful_call_resets_the_consecutive_failure_streak
    _config, snapshot, supervisor = setup_environment({}, "MCP_TEST_SERVER_EXIT_MID_CALL" => "1")
    echo = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    sleeper = descriptor_for(snapshot, "sleep_ms")

    assert_raises(Tamoz::Mcp::AmbiguousOutcomeError) do
      Invocation.call(sleeper, { "ms" => 1 }, snapshot: snapshot, supervisor: supervisor)
    end
    assert_equal 1, supervisor.consecutive_failures
    assert_equal :degraded, supervisor.state

    supervisor.restart # caller recovers the crashed process; the streak survives

    outcome = Invocation.call(echo, { "value" => "ok" }, snapshot: snapshot, supervisor: supervisor)

    assert_equal :succeeded, outcome.status
    assert_equal 0, supervisor.consecutive_failures, "a successful round-trip breaks the consecutive streak"
    assert_equal :ready, supervisor.state
  ensure
    supervisor&.close
  end

  def test_read_only_calls_retry_once_through_the_supervisor_restart_budget
    config, snapshot, supervisor = setup_environment({}, "MCP_TEST_SERVER_EXIT_MID_CALL" => "1")
    retrying = Supervisor.new(
      config,
      retry_budget: 1,
      base_backoff: 0.01,
      max_backoff: 0.05,
      random: Random.new(42)
    )
    descriptor = descriptor_for(snapshot, "sleep_ms", effect_class: :read_only)
    first_pid = retrying.pid

    error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "ms" => 1 }, snapshot: snapshot, supervisor: retrying)
    end

    assert error.retryable?
    assert_equal 2, retrying.consecutive_failures, "the retry consumed one restart, then the budget was exhausted"
    refute retrying.open?, "2 failures stay below the default threshold of 3"
    refute_nil retrying.pid, "a fresh process was spawned by the restart"
    assert_equal :degraded, retrying.state
  ensure
    retrying&.close
    supervisor&.close
  end

  def test_available_check_fails_typed_when_supervisor_is_retired
    _config, snapshot, supervisor = setup_environment
    descriptor = descriptor_for(snapshot, "echo_constant", effect_class: :read_only)
    supervisor.close

    error = assert_raises(Tamoz::Mcp::UnavailableError) do
      Invocation.call(descriptor, { "value" => "x" }, snapshot: snapshot, supervisor: supervisor)
    end

    assert error.retryable?
    assert_match(/retired/, error.message)
  end
end
