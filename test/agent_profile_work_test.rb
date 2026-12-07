# frozen_string_literal: true

# rubocop:disable Metrics/AbcSize, Minitest/MultipleAssertions

require_relative 'test_helper'
require_relative 'support/autonomy_case'
require_relative 'support/work_loop_fixtures'

# Plumbing only: a scripted provider proves the profile's work section reaches the work turn.
class AgentProfileWorkTest < Minitest::Test
  include AutonomyCase

  SKILL_TEXT = 'Read note.txt and report what it says.'

  def test_the_work_section_is_validated_and_digested
    with_runtime do |runtime|
      base = Tamoz::Agent::Profile.preview(profile_path(runtime)).canonical_digest
      set_work(runtime, 'max_model_calls' => 3, 'max_seconds' => nil)
      profile = Tamoz::Agent::Profile.preview(profile_path(runtime))

      assert_equal({ 'max_model_calls' => 3, 'max_seconds' => nil }, profile.work)
      refute_equal base, profile.canonical_digest
      [{ 'max_tool_calls' => 0 }, { 'max_seconds' => 1.5 }, { 'retries' => 1 },
       { 'skill' => { 'name' => 'plant-analyst' } },
       { 'skill' => { 'name' => 'x', 'digest' => 'md5:00' } }].each do |work|
        set_work(runtime, work)
        assert_raises(Tamoz::Agent::Profile::ValidationError, work.inspect) do
          Tamoz::Agent::Profile.preview(profile_path(runtime))
        end
      end
    end
  end

  def test_the_profile_limits_bound_a_work_turn
    with_runtime do |runtime|
      File.write(File.join(runtime.workspace, 'note.txt'), "hello\n")
      set_work(runtime, 'max_model_calls' => 1, 'max_seconds' => nil)
      model = WorkLoopFixtures::ScriptedConversationModel.new(
        turns: [{ calls: [['read_file', { 'path' => 'note.txt' }]] }, { content: 'a second call' }],
        summary: ->(_messages) { 'handed off' }
      )
      run_one(runtime, model)

      assert_equal 1, model.stages.count(:work_step)
    end
  end

  def test_a_pinned_skill_is_loaded_and_a_changed_one_refuses_the_session
    with_runtime do |runtime|
      skill_dir = write_skill(File.join(runtime.dir, 'skills'), 'plant-analyst')
      runtime.enable_source('skills')
      runtime.rewrite_profile_for_skills
      set_work(runtime, 'skill' => { 'name' => 'plant-analyst', 'digest' => skill_digest(runtime, 'plant-analyst') })
      model = WorkLoopFixtures::ScriptedConversationModel.new(turns: [{ content: 'done' }])
      run_one(runtime, model)

      assert_includes model.requests.first, SKILL_TEXT

      skill_file = File.join(skill_dir, 'SKILL.md')
      File.write(skill_file, "#{File.read(skill_file)}\nAlso act.\n")
      changed = WorkLoopFixtures::ScriptedConversationModel.new(turns: [{ content: 'must not run' }])
      status, error = run_one(runtime, changed)

      refute_equal 0, status
      assert_match(/profile skill "plant-analyst" is sha256:/, error)
      assert_empty changed.requests
    end
  end

  private

  def run_one(runtime, model)
    factory = ->(_options) { model }
    status = runtime.cli(['queue', 'add', '--task', 'Read note.txt', '--profile', 'trusted'], factory:)
    error = runtime.err
    runtime.cli(%w[--work-routing worker --once --json], factory:)
    [status, error]
  end

  def profile_path(runtime) = File.join(runtime.dir, 'profiles', 'trusted.yaml')

  def set_work(runtime, work)
    document = Psych.safe_load_file(profile_path(runtime))
    document['work'] = work
    File.write(profile_path(runtime), Psych.dump(document))
    File.chmod(0o600, profile_path(runtime))
  end

  def skill_digest(runtime, name)
    snapshot = Tamoz::Skills.compile(
      sources: [Tamoz::Skills::SkillSource.new(id: 'operator', root: File.join(runtime.dir, 'skills'),
                                               trust: 'operator', precedence: 0)]
    )
    Tamoz::Skills::Catalog.new(snapshot).identity(name).fetch('tree_digest')
  end
end

# rubocop:enable Metrics/AbcSize, Minitest/MultipleAssertions
