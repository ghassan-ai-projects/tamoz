# frozen_string_literal: true

# -- each test assembles a whole scripted turn.

require_relative 'test_helper'
require_relative 'support/work_loop_fixtures'

# FC3, part one: what the model has been shown, and who owns that claim. Every test here drives
# the real gate with a scripted provider, so it is plumbing evidence, never intelligence.
class WorkLoopObservationTest < Minitest::Test
  include WorkLoopFixtures

  FILES = { 'lib/value.rb' => "VALUE = 1\n" }.freeze
  BOGUS_DIGEST = Digest::SHA256.hexdigest('not the file')

  def run_turns(root, adapter, turns)
    model = ScriptedConversationModel.new(turns:)
    session = work_session(model:, root:, adapter:)
    [session.start('Set VALUE to 2', thread: 'work', request_id: 'work-1'), model]
  end

  def read_call(path) = ['read_file', { 'path' => path }]

  def test_a_patch_to_a_file_never_read_is_refused_not_observed
    with_work_workspace(files: FILES) do |root, adapter|
      turns = [{ calls: [plan_call] }, { calls: [patch_call(root, 'lib/value.rb', 'VALUE = 1', 'VALUE = 2')] },
               { content: 'Stopped.' }]
      outcome, model = run_turns(root, adapter, turns)

      assert_match(%r{Error \[not_observed\]: read lib/value\.rb first}, tool_results(model).last)
      assert_equal "VALUE = 1\n", File.read(File.join(root, 'lib/value.rb'))
      assert_empty outcome.state.fetch(:effect_intents, []),
                   'a refusal before approval must not journal an effect intent'
    end
  end

  def test_a_patch_after_an_external_change_is_refused_stale_file
    with_work_workspace(files: FILES) do |root, adapter|
      external = "VALUE = 1\n# someone else wrote this\n"
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/value.rb')] },
               lambda { |_|
                 File.write(File.join(root, 'lib/value.rb'), external)
                 { calls: [patch_call(root, 'lib/value.rb', 'VALUE = 1', 'VALUE = 2')] }
               }, { content: 'Stopped.' }]
      outcome, model = run_turns(root, adapter, turns)

      assert_match(%r{Error \[stale_file\]: lib/value\.rb changed since you last read it}, tool_results(model).last)
      assert_equal external, File.read(File.join(root, 'lib/value.rb')), 'the refusal must leave the file untouched'
      assert_empty outcome.state.fetch(:effect_intents, [])
    end
  end

  def test_a_second_patch_after_a_first_needs_no_re_read
    with_work_workspace(files: FILES) do |root, adapter|
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/value.rb')] },
               { calls: [patch_call(root, 'lib/value.rb', 'VALUE = 1', 'VALUE = 2')] },
               { calls: [patch_call(root, 'lib/value.rb', 'VALUE = 2', 'VALUE = 3')] },
               { content: 'Done.' }]
      _, model = run_turns(root, adapter, turns)
      results = tool_results(model)

      assert_equal "VALUE = 3\n", File.read(File.join(root, 'lib/value.rb'))
      assert_equal 4, results.length, 'plan, read and two patches'
      refute_match(/Error/, results.last)
    end
  end

  def test_the_ledger_pins_the_version_and_the_models_digest_is_ignored
    with_work_workspace(files: FILES) do |root, adapter|
      wrong = ['apply_patch', { 'path' => 'lib/value.rb', 'expected_sha256' => BOGUS_DIGEST,
                                'before' => 'VALUE = 1', 'after' => 'VALUE = 2' }]
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/value.rb')] }, { calls: [wrong] },
               { content: 'Done.' }]
      _, model = run_turns(root, adapter, turns)

      assert_equal "VALUE = 2\n", File.read(File.join(root, 'lib/value.rb')),
                   'the ledger version decides, not the digest the model sent'
      refute_match(/Error/, tool_results(model).last)
    end
  end

  # The discriminator the wrong-digest case cannot be: here the model's digest is the one it was
  # told to use at read time — still the value a gate that re-derived from disk would use — and the
  # file has moved since. Only the ledger refuses it.
  def test_a_correct_but_stale_model_digest_is_still_refused
    with_work_workspace(files: FILES) do |root, adapter|
      empty = Digest::SHA256.hexdigest('')
      stale = ['apply_patch', { 'path' => 'lib/value.rb', 'expected_sha256' => empty,
                                'before' => 'VALUE = 1', 'after' => 'VALUE = 2' }]
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/value.rb')] },
               lambda { |_|
                 File.write(File.join(root, 'lib/value.rb'), "VALUE = 1\n# who\n")
                 { calls: [stale] }
               }, { content: 'Stopped.' }]
      outcome, model = run_turns(root, adapter, turns)

      assert_match(/Error \[stale_file\]/, tool_results(model).last)
      assert_empty outcome.state.fetch(:effect_intents, [])
    end
  end

  def test_an_unranged_read_gets_the_default_window_and_is_never_spilled
    with_work_workspace(files: long_file(5_000)) do |root, adapter|
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/long.rb')] }, { content: 'Stopped.' }]
      outcome, model = run_turns(root, adapter, turns)
      result = tool_results(model).last

      assert_match(/lines: 1-800 of 5000/, result)
      assert_match(/continue with offset 801/, result)

      entry = outcome.state.fetch(:work_entries).find { |candidate| candidate['name'] == 'read_file' }

      refute(entry['spilled'], 'a read result is re-readable and never spilled')
    end
  end

  # The line window is not the only bound: one window of 200-character lines cannot fit
  # `read.max_bytes`, and the byte cap is what cuts it.
  def test_the_default_window_stays_inside_the_read_byte_budget
    with_work_workspace(files: long_lines(5_000)) do |root, adapter|
      turns = [{ calls: [plan_call] }, { calls: [read_call('lib/long.rb')] }, { content: 'Stopped.' }]
      _, model = run_turns(root, adapter, turns)
      result = tool_results(model).last

      assert_operator result.bytesize, :<, Tamoz::Tools::ReadOperations::MAX_RANGE_BYTES + 512
      assert_match(/truncated; continue with offset \d+/, result)
    end
  end

  def recalling(text, arguments = {})
    with_work_workspace(files: { 'lib/long.rb' => text }) do |root, adapter|
      recall = lambda do |messages|
        locator = messages.last.fetch('content')[/artifact:sha256:[0-9a-f]{64}/]
        { calls: [['recall_output', { 'locator' => locator }.merge(arguments)]] }
      end
      search = ['search_text', { 'query' => 'x', 'path' => 'lib/long.rb' }]
      outcome, model = run_turns(root, adapter, [{ calls: [search] }, recall, { content: 'Stopped.' }])
      yield outcome.state.fetch(:work_entries).find { |entry| entry['name'] == 'recall_output' }, tool_results(model)
    end
  end

  def test_a_read_back_of_a_stored_result_is_shown_not_stored_again
    recalling(long_lines(100).fetch('lib/long.rb'), 'offset' => 20) do |entry, results|
      refute(entry['spilled'], 'a read-back stored again can never be read')
      assert_match(/ 40$/, results.last)
      assert_match(/continue with offset \d+/, results.last)
    end
  end

  def test_a_read_back_of_one_very_long_line_stays_inside_the_inline_budget
    recalling("#{'x' * 60_000}\n") do |entry, results|
      refute(entry['spilled'])
      assert_operator results.last.bytesize, :<, 8192 + 512
      assert_match(/continue with offset 2/, results.last)
    end
  end

  # A created file is not an observed one: `create_file` refuses to overwrite, so the model cannot
  # have seen bytes it brought into existence in the same breath. Without this, one create_file
  # followed by an apply_patch is a blind edit with extra steps.
  def test_a_file_the_model_created_is_not_an_observation
    with_work_workspace(files: FILES) do |root, adapter|
      turns = [{ calls: [plan_call] },
               { calls: [['create_file', { 'path' => 'lib/new.rb', 'content' => "VALUE = 0\n" }]] },
               { calls: [['apply_patch', { 'path' => 'lib/new.rb', 'before' => 'VALUE = 0',
                                           'after' => 'VALUE = 1' }]] },
               { content: 'Stopped.' }]
      _, model = run_turns(root, adapter, turns)

      assert_match(%r{Error \[not_observed\]: read lib/new\.rb first}, tool_results(model).last)
      assert_equal "VALUE = 0\n", File.read(File.join(root, 'lib/new.rb'))
    end
  end

  def test_a_pipeline_read_is_unchanged_by_the_work_window
    with_work_workspace(files: long_file(5_000)) do |root, _adapter|
      toolbox = Tamoz::Tools::Toolbox.new(root:, allow_changes: true, checks: {})

      text = toolbox.execute('read_file', 'path' => 'lib/long.rb')

      refute_match(/truncated/, text)
      assert_equal 'line 5000', text.lines.last.chomp
    end
  end

  def long_file(lines) = { 'lib/long.rb' => (1..lines).map { |number| "line #{number}\n" }.join }

  # Same length, 200 characters a line: one window of these cannot fit the 50 KiB read budget, so
  # the byte cap — not the line window — is what cuts the result.
  def long_lines(lines) = { 'lib/long.rb' => (1..lines).map { |number| "#{'x' * 190} #{number}\n" }.join }
end
