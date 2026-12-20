# frozen_string_literal: true

module Tamoz
  module Agent
    # Durable session command entry points. Lifecycle driving, authority policy,
    # and rendering remain on CLI; this module owns only command argument flow.
    # :reek:ControlParameter — --force is the CLI's explicit cancellation policy.
    # :reek:DataClump — (options, argv) is the established subcommand signature.
    # :reek:DuplicateMethodCall — repeated reads preserve validation and output order.
    # :reek:FeatureEnvy — renderers and guards intentionally inspect boundary values.
    # :reek:LongParameterList — submission requires the four parts of effect identity.
    # :reek:NestedIterators — OptionParser and durable execution are nested block APIs.
    # :reek:TooManyStatements — command entry points spell out ordered operator flows.
    # :reek:UncommunicativeVariableName — `e` follows the enforced rescue convention.
    # :reek:UtilityFunction — parsing/submission helpers belong beside their commands.
    # rubocop:disable Metrics/ModuleLength -- one private command family; every
    # command and helper stays within the method ceilings.
    module CLISessionCommands
      # The `tamoz resolve` vocabulary: exactly the three states the effect
      # journal can be resolved into (`effect_journal.rb:630-636`). Public
      # because it is the module's one piece of shared vocabulary, not a
      # helper — the private section below starts after it.
      RESOLUTIONS = %w[succeeded failed abandoned].freeze

      # These methods were private on CLI and remain private after inclusion.

      private

      def cmd_ask(options, argv)
        task = control_value!(argv, 'TASK')

        profile = load_operator_profile(options)
        thread_id = resolve_thread_id(options)
        # DR-5 RC1: the request id exists BEFORE authority resolution so a consumed
        # transition can be marked with the id that actually executes the turn.
        request_id = SecureRandom.uuid
        profile = resolve_session_authority(options, thread_id, profile, boundary: true, request_id:)
        run_durable(options, thread_id, profile:, request_id:) do |session, request_id, owner_id|
          turn_driver(session, thread_id:, owner_id:, options:).turn(task, request_id:)
        end
      end

      # A deep-research turn: the plan is shown before any search, the cited report lands in the workspace's research/.
      def cmd_deep_research(options, argv)
        raise OptionParser::InvalidArgument, 'tamoz deep-research is read-only; drop --allow-changes' if
          options[:allow_changes]

        cmd_ask(options.merge(work_routing: true, approval_profile: 'plan', research: true), argv)
      end

      # The durable tool-calling work loop (docs/coding-harness): same session, same approvals.
      def cmd_code(options, argv)
        raise OptionParser::InvalidArgument, 'tamoz code needs --allow-changes or a --profile' unless
          options[:allow_changes] || options[:profile]

        thread = options[:session] && File.join(@sessions.resolve_session_dir(options), options[:session])
        if thread && File.exist?("#{thread}.sqlite3") && !File.exist?("#{thread}.harness.json")
          raise OptionParser::InvalidArgument, "thread #{options[:session]} is not a work thread"
        end

        cmd_ask(options.merge(work_routing: true), argv)
      end

      # A read-only work turn under the plan approval profile: the operator's probes, then a findings report.
      def cmd_investigate(options, argv)
        raise OptionParser::InvalidArgument, 'tamoz investigate is read-only; drop --allow-changes' if
          options[:allow_changes]

        cmd_ask(options.merge(work_routing: true, approval_profile: 'plan'), argv)
      end

      # A work thread's surface, guidance and persona are pinned at its first turn, so a follow-up,
      # resume or continue builds the same header and body without repeating the flags.
      def work_harness(options, thread_id)
        pin = File.join(@sessions.resolve_session_dir(options), "#{thread_id}.harness.json")
        return pinned_work_harness(options, pin) if File.exist?(pin)

        reject_work_flags_off_the_work_route!(options)
        return {} unless options[:work_routing]

        fresh_harness(options, pin)
      end

      def pinned_work_harness(options, pin)
        pinned = pinned_harness(pin, options[:subagents])
        if options[:skill] && options[:skill] != pinned[:skill]
          raise OptionParser::InvalidArgument,
                "this thread's skill was pinned at its first turn (#{pinned[:skill] || 'none'})"
        end

        pinned
      end

      def reject_work_flags_off_the_work_route!(options)
        return if options[:work_routing]

        raise OptionParser::InvalidArgument, '--subagents applies only to tamoz code and tamoz investigate' if
          options[:subagents]
        raise OptionParser::InvalidArgument, '--skill applies only to tamoz code and tamoz investigate' if
          options[:skill]
      end

      def fresh_harness(options, pin)
        settings = { surface: :cli, guidance_files: guidance_files(options), persona: operator_persona(options) }
        settings[:subagents] = options[:subagents] if options[:subagents]
        settings[:skill] = options[:skill] if options[:skill]
        settings[:research_budgets] = options[:research_budgets] if options[:research_budgets]
        Tamoz::Core::AtomicFile.replace(pin, JSON.generate(settings.except(:surface)), mode: 0o600)
        settings
      end

      # A work thread (one with a pinned harness) resumes on the work route, so its subagents are built again.
      def pinned_routing(options, thread_id)
        pin = File.join(@sessions.resolve_session_dir(options), "#{thread_id}.harness.json")
        File.exist?(pin) ? options.merge(work_routing: true) : options
      end

      def pinned_harness(pin, subagents)
        settings = JSON.parse(File.read(pin)).transform_keys(&:to_sym).merge(surface: :cli)
        return settings if subagents.nil? || subagents == settings[:subagents]

        pinned = Array(settings[:subagents]).join(', ')
        raise OptionParser::InvalidArgument,
              "this thread's subagents were pinned at its first turn (#{pinned.empty? ? 'none' : pinned})"
      end

      def guidance_files(options)
        root = options[:root] || Dir.pwd
        Array(options[:guidance]).each do |name|
          raise OptionParser::InvalidArgument, "--guidance #{name}: no such file in the workspace root" unless
            File.file?(File.join(root, name))
        end
      end

      def operator_persona(options)
        directory = options[:runtime_dir] || @env['TAMOZ_RUNTIME_DIR']
        path = directory && File.join(directory, 'persona.md')
        return nil unless path && File.file?(path) && !File.symlink?(path)
        raise OptionParser::InvalidArgument, "#{path} exceeds 16384 bytes" if File.size(path) > 16_384

        File.read(path, encoding: Encoding::UTF_8)
      end

      def cmd_resume(options, argv)
        resume_options = parse_resume_options(argv)
        thread_id = extract_thread!(argv)
        options = pinned_routing(options, thread_id)
        profile = load_operator_profile(options)
        profile = resolve_session_authority(options, thread_id, profile, boundary: false)
        run_durable(options, thread_id, read_only: false, profile:) do |session, request_id, owner_id|
          session.verify_skill_binding!(thread: thread_id)
          turn_driver(session, thread_id:, owner_id:, options:).resume(request_id:, resume_options:)
        end
      end

      def parse_resume_options(argv)
        options = {}
        OptionParser.new do |value|
          value.on('--answer ANSWER', 'Non-interactive answer') { |entry| options[:answer] = entry }
          value.on('--recover', 'Force recovery before resuming') { options[:recover] = true }
          value.on('--approval-profile NAME', 'Approval policy profile for this session') do |entry|
            options[:approval_profile] = entry
          end
        end.parse!(argv)
        options
      end

      def cmd_continue(options, argv)
        thread_id = extract_thread!(argv)
        options = pinned_routing(options, thread_id)
        profile = load_operator_profile(options)
        profile = resolve_session_authority(options, thread_id, profile, boundary: false)
        run_durable(options, thread_id, read_only: false, profile:) do |session, request_id, owner_id|
          session.verify_skill_binding!(thread: thread_id)
          turn_driver(session, thread_id:, owner_id:, options:).continue(request_id:)
        end
      end

      def cmd_list(options)
        require 'tamoz/sqlite'

        session_dir = @sessions.resolve_session_dir(options)
        pattern = File.join(session_dir, '*.sqlite3')
        files = Dir.glob(pattern)
        if options[:json]
          render_thread_list_json(files, options)
        else
          render_thread_list_human(files, options)
        end
        0
      rescue Tamoz::SQLite::Error, SQLite3::Exception => e
        @err.puts "tamoz: #{e.message}"
        1
      end

      def render_thread_list_json(files, options)
        threads = files.filter_map { |path| list_entry(path, options) }
        @out.puts JSON.generate('threads' => threads)
      end

      def render_thread_list_human(files, options)
        if files.empty?
          @out.puts 'No sessions found.'
          return
        end

        @out.puts 'THREAD                 STATUS     LAST_UPDATED         SUMMARY'
        files.each do |path|
          entry = list_entry(path, options)
          render_thread_list_entry(entry) if entry
        end
      end

      def render_thread_list_entry(entry)
        @out.puts format(
          '%-22<thread>s %-10<status>s %-20<updated>s %<summary>s',
          thread: entry['thread_id'], status: entry['status'],
          updated: Time.at(entry['updated_at_ms'] / 1000.0).strftime('%Y-%m-%d %H:%M'),
          summary: entry['summary']
        )
      end

      def cmd_show(options, argv)
        transcript = 50
        OptionParser.new do |value|
          value.on('--transcript N', Integer, 'Show last N records') { |entry| transcript = entry }
        end.parse!(argv)
        thread_id = extract_thread!(argv)

        run_durable(options, thread_id, read_only: true) do |session, _request_id, _owner_id|
          view = session.view(thread: thread_id)
          render_show(view, thread_id:, transcript:, json: options[:json])
          exit_for_view(view)
        end
      end

      def cmd_follow_up(options, argv)
        thread_id = extract_thread!(argv)
        task = control_value!(argv, 'TASK')

        profile = load_operator_profile(options)
        # DR-5 RC1: same request-id-before-authority rule as cmd_ask — a consumed
        # transition must be marked with the id of the ask that actually runs.
        request_id = SecureRandom.uuid
        profile = resolve_session_authority(options, thread_id, profile, boundary: true, request_id:)
        run_durable(options, thread_id, read_only: false, profile:, request_id:) do |session, request_id, owner_id|
          session.verify_skill_binding!(thread: thread_id)
          request = submit_follow_up(session, task, thread_id, request_id)
          driver = turn_driver(session, thread_id:, owner_id:, options:)
          view = driver.drain(tracked_request: request)
          driver.queued?(request) ? CLI::EXIT_PAUSED : exit_for_view(view)
        end
      end

      def submit_follow_up(session, task, thread_id, request_id)
        session.app.durable_runner.submit(
          SessionPlanningContext.follow_up_payload(
            session.app.checkpointer,
            thread_id:,
            request_id:,
            text: task
          ),
          thread: thread_id,
          request_id:,
          operation: :turn,
          delivery: :queue
        )
      end

      def cmd_redirect(options, argv)
        thread_id = extract_thread!(argv)
        task = control_value!(argv, 'new task')

        profile = load_operator_profile(options)
        profile = resolve_session_authority(options, thread_id, profile, boundary: false)
        run_durable(options, thread_id, read_only: false, profile:) do |session, request_id, owner_id|
          session.verify_skill_binding!(thread: thread_id)
          submit_redirect(session, task, thread_id, request_id)
          view = turn_driver(session, thread_id:, owner_id:, options:).drain
          exit_for_view(view)
        end
      end

      def submit_redirect(session, task, thread_id, request_id)
        session.app.durable_runner.submit(
          { 'task' => task },
          thread: thread_id,
          request_id:,
          operation: :redirect,
          delivery: :redirect
        )
      end

      def cmd_cancel(options, argv)
        force = parse_cancel_force(argv)
        thread_id = extract_thread!(argv)

        run_durable(options, thread_id, read_only: false) do |session, request_id, owner_id|
          view = session.view(thread: thread_id)
          validate_cancellable!(view, force)
          submit_cancel(session, thread_id, request_id)
          view = turn_driver(session, thread_id:, owner_id:, options:).drain
          cancel_exit(view)
        end
      end

      def parse_cancel_force(argv)
        force = false
        OptionParser.new do |value|
          value.on('--force', 'Cancel even if the thread is not active') { force = true }
        end.parse!(argv)
        force
      end

      def validate_cancellable!(view, force)
        return if %i[running paused].include?(view.status) || force

        raise ArgumentError,
              "thread status is #{view.status}; use --force to cancel anyway"
      end

      def submit_cancel(session, thread_id, request_id)
        session.app.durable_runner.submit(
          { 'task' => { 'cancel' => true, 'reason' => 'cancelled_by_user' } },
          thread: thread_id,
          request_id:,
          operation: :redirect,
          delivery: :redirect
        )
      end

      # The §2.6 operator surface: a durable per-thread control message the
      # worker applies at its next durable boundary. Delivery waits in the
      # request inbox like any other message, so it can never jump ahead of an
      # unsettled turn.
      def submit_mode_switch(session, thread_id, request_id, mode)
        session.app.durable_runner.submit(
          { 'mode' => mode },
          thread: thread_id,
          request_id:,
          operation: :mode_switch,
          delivery: :queue
        )
      end

      def cancel_exit(view)
        return exit_for_view(view) unless view.state&.fetch(:terminal_reason, nil) == 'cancelled_by_user'
        return exit_for_cancellation if @cancellation&.cancelled?

        0
      end

      def cmd_resolve(options, argv)
        thread_id = extract_thread!(argv)
        effect_key, status, status_symbol = parse_resolution(argv)
        run_durable(options, thread_id, read_only: false) do |session, _request_id, owner_id|
          session.resolve_effect(
            thread: thread_id,
            effect_key:,
            status: status_symbol,
            actor: 'tamoz.cli',
            evidence: { 'command' => 'tamoz resolve', 'status' => status },
            owner_id:
          )
          @out.puts "Resolved #{effect_key} as #{status}." unless options[:json]
          0
        end
      end

      # The typed context controls (phase 3 work item 1) on the durable CLI:
      # the same SessionContextControls operations the channel gateway invokes,
      # producing the same projection documents — JSON output IS the document,
      # text output renders it through the shared Comms::ControlReply line.
      def cmd_reset(options, argv)
        run_control_mutation(options, argv) do |session, thread_id, request_id|
          session.reset_episode(thread: thread_id, request_id:)
        end
      end

      def cmd_compact(options, argv)
        run_control_mutation(options, argv) do |session, thread_id, request_id|
          session.compact_transcript(thread: thread_id, request_id:)
        end
      end

      def cmd_think(options, argv)
        thread_id = extract_thread!(argv)
        depth = control_value!(argv, 'DEPTH')
        run_durable(options, thread_id) do |session, request_id, _owner_id|
          emit_control_document(session.set_reasoning_depth(thread: thread_id, request_id:, depth:), options)
          0
        end
      end

      def cmd_verbose(options, argv)
        thread_id = extract_thread!(argv)
        verbosity = control_value!(argv, 'MODE')
        run_durable(options, thread_id) do |session, request_id, _owner_id|
          emit_control_document(session.set_answer_verbosity(thread: thread_id, request_id:, verbosity:), options)
          0
        end
      end

      def cmd_usage(options, argv)
        run_control_read(options, argv) { |session, thread_id| session.usage_report(thread: thread_id) }
      end

      def cmd_context(options, argv)
        run_control_read(options, argv) { |session, thread_id| session.context_report(thread: thread_id) }
      end

      def run_control_mutation(options, argv)
        thread_id = extract_thread!(argv)
        run_durable(options, thread_id) do |session, request_id, _owner_id|
          emit_control_document(yield(session, thread_id, request_id), options)
          0
        end
      end

      def run_control_read(options, argv)
        thread_id = extract_thread!(argv)
        run_durable(options, thread_id, read_only: true) do |session, _request_id, _owner_id|
          emit_control_document(yield(session, thread_id), options)
          0
        end
      end

      def control_value!(argv, label)
        words = argv.take_while { |word| word != '--' }
        print_help if %w[-h --help].include?(words.find { |word| word.start_with?('--') || word == '-h' })
        option = words.find { |word| @parser.option?(word) }
        if option
          raise OptionParser::InvalidOption,
                "#{option} (options go before the verb; text after a bare -- is always task text)"
        end

        value = (words + argv.drop(words.length + 1)).join(' ').strip
        raise OptionParser::MissingArgument, label if value.empty?

        value
      end

      def print_help
        @parser.parse(['--help'])
        throw :tamoz_subcommand_help, 0
      end

      # JSON mode prints the projection document itself (the stable session-layer
      # schema); text mode prints the same bounded line the channel replies with.
      def emit_control_document(projection, options)
        document = projection.document
        if options[:json]
          @out.puts JSON.generate(document)
        else
          @out.puts Comms::ControlReply.line(document.fetch('control'), document)
        end
      end

      # The word an operator types IS the state that gets recorded.
      #
      # This used to accept `unknown` and durably record `:failed`, which is one
      # word meaning two different things depending on which entry path you came
      # in through — and worse, it recorded a verdict the operator did not give.
      # `unknown` is the state an effect is being resolved OUT of; it is not one
      # of the three the journal can be resolved INTO
      # (`effect_journal.rb:630-636`), so it is refused with the vocabulary that
      # works instead of being silently translated.
      def parse_resolution(argv)
        effect_key = argv.shift
        status = argv.shift
        raise OptionParser::MissingArgument, 'EFFECT_KEY' if effect_key.to_s.empty?
        raise OptionParser::MissingArgument, 'STATUS' if status.to_s.empty?

        unless RESOLUTIONS.include?(status)
          hint = status == 'unknown' ? ' (`unknown` is the state being resolved, not a resolution)' : ''
          raise OptionParser::InvalidArgument,
                "status must be #{RESOLUTIONS.join(', ')}#{hint}"
        end

        [effect_key, status, status.to_sym]
      end
    end
    # rubocop:enable Metrics/ModuleLength
  end
end
