# frozen_string_literal: true

require 'digest'
require 'pathname'

require_relative 'check_receipt'
require_relative 'check_runner'
require_relative 'creation_operations'
require_relative 'patch_operations'
require_relative 'patch_preparation'
require_relative 'path_resolver'
require_relative 'read_operations'
require_relative 'staging_reaper'
require_relative 'tool_argument_validator'
require_relative 'tool_catalog'
require_relative 'tool_policy_normalizer'

module Tamoz
  module Tools
    # Public capability façade. Policy, execution, and filesystem boundaries live in collaborators.
    # :reek:BooleanParameter :reek:ControlParameter :reek:DataClump :reek:DuplicateMethodCall
    # :reek:FeatureEnvy :reek:InstanceVariableAssumption :reek:LongParameterList :reek:MissingSafeMethod
    # :reek:RepeatedConditional :reek:TooManyConstants :reek:TooManyInstanceVariables
    # :reek:TooManyMethods :reek:TooManyStatements :reek:UtilityFunction
    class Toolbox
      MAX_FILE_BYTES = 64 * 1024
      MAX_REPLACEMENTS = 32
      MAX_DIRECTORY_ENTRIES = 200
      MAX_SEARCH_FILES = 2_000
      MAX_SEARCH_RESULTS = 100
      MAX_PATCH_BYTES = 64 * 1024
      MAX_CHECK_OUTPUT_BYTES = 64 * 1024
      DEFAULT_CHECK_TIMEOUT = 60.0
      READ_DESCRIPTIONS = ToolCatalog::READ_DESCRIPTIONS
      ACTION_DESCRIPTIONS = ToolCatalog::ACTION_DESCRIPTIONS
      READ_TOOLS = %w[read_file list_directory search_text glob].freeze
      private_constant :READ_TOOLS
      SKILL_DESCRIPTIONS = ToolCatalog::SKILL_DESCRIPTIONS
      PROMPT_SURFACE_DOMAIN = ToolCatalog::PROMPT_SURFACE_DOMAIN
      CHECK_SAFETIES = %i[read_only idempotent unsafe].freeze
      DEFAULT_CHECK_SAFETY = :unsafe
      CREDENTIAL_ENV_PATTERN = CheckRunner::ENV_PATTERN
      CREDENTIAL_ENV_NAMES = CheckRunner::ENV_NAMES
      STAGING_PATTERN = StagingReaper::PATTERN
      STAGING_STALE_SECONDS = StagingReaper::DEFAULT_AGE
      MAX_REAPED_STAGING_FILES = StagingReaper::MAX_FILES

      attr_reader :root, :checks, :check_timeout, :check_safeties, :skills, :skill_catalog, :reaped_staging, :catalog_digest, :prompt_surface_digest

      def initialize(
        root:,
        allow_changes: false,
        checks: {},
        check_timeout: DEFAULT_CHECK_TIMEOUT,
        check_safeties: {},
        allowed_tools: nil,
        skills: Tamoz::Skills.empty,
        reap_staging: true
      )
        @root = Pathname.new(root).expand_path.realpath.freeze
        raise ToolError, 'workspace root is not a directory' unless @root.directory?
        @path_resolver = PathResolver.new(@root)
        validate_options(allow_changes, check_timeout, skills)
        @allow_changes = allow_changes
        @check_timeout = check_timeout.to_f
        @skills = skills
        @skill_catalog = Tamoz::Skills::Catalog.new(skills)
        catalog = ToolCatalog.new(allow_changes:, checks:, check_safeties:, allowed_tools:, skills:)
        assign_catalog(catalog)
        @argument_validator = ToolArgumentValidator.new(
          names: @descriptions.keys, checks: @checks, path_resolver: @path_resolver, skill_catalog: @skill_catalog
        )
        @reaped_staging = @allow_changes && reap_staging ? StagingReaper.new(@root).reap : [].freeze
      rescue SystemCallError
        raise ToolError, 'workspace root is unavailable'
      end

      def self.credential_free_env(env = ENV) = CheckRunner.credential_free_env(env)
      def self.credential_env?(name) = CheckRunner.credential_env?(name)

      def self.observe(path)
        return {'state' => 'absent'} unless path.exist?
        return {'state' => 'not_a_regular_file'} unless path.file?
        return {'state' => 'symlink'} if path.symlink?

        content = path.read(mode: 'rb')
        {'state' => Digest::SHA256.hexdigest(content), 'mode' => path.stat.mode & 0o777}
      rescue SystemCallError
        {'state' => 'unreadable'}
      end

      def descriptions = @descriptions
      def schemas = @catalog.schemas
      def names = descriptions.keys
      def allowed_tools = @allowed_tools

      def read_only_names
        candidates = ToolCatalog::READ_DESCRIPTIONS.keys
        candidates += ToolCatalog::SKILL_DESCRIPTIONS.keys unless @skills.empty?
        candidates.select { |name| @allowed_tools.include?(name) }
      end

      def skill_catalog_digest = @skills.catalog_digest
      def skill_catalog_prompt = Tamoz::Skills.render_catalog(@skills)
      def skill_identity(reference) = @skill_catalog.identity(reference)
      def render_skill(reference) = Tamoz::Skills.render_load(@skill_catalog.resolve(reference), available_tools: names)
      def skill_epoch = @skills.empty? ? Tamoz::Core::LEGACY_SKILL_EPOCH : @skills.epoch
      def action_capable? = @allow_changes
      def check_safety(name) = @catalog.check_safety(name)

      def maximum_effect_output_bytes(name)
        case String(name)
        when 'apply_patch', 'create_file' then 6 * 1024
        when 'run_check' then MAX_CHECK_OUTPUT_BYTES + 1024
        else 0
        end
      end

      def validate(name, arguments) = @argument_validator.validate(name, arguments)

      def execute(name, arguments)
        normalized_name = String(name)
        normalized_arguments = validate(normalized_name, arguments)
        case normalized_name
        when *READ_TOOLS then run_read_tool(normalized_name, normalized_arguments)
        when 'apply_patch' then PatchOperations.new(self).apply(normalized_arguments)
        when 'run_check' then CheckRunner.new(self).run(normalized_arguments)
        when 'create_file' then CreationOperations.new(self).create(normalized_arguments)
        when 'load_skill' then load_skill(normalized_arguments)
        when 'read_skill_resource' then read_skill_resource(normalized_arguments)
        else raise ToolError, "unknown tool #{normalized_name.inspect}"
        end
      end

      def effect_intent(name, arguments)
        normalized_name = String(name)
        normalized_arguments = validate(normalized_name, arguments)
        case normalized_name
        when 'apply_patch'
          patch = patch_operations.prepare(patch_operations.resolved_arguments(normalized_arguments))
          {'path' => normalized_arguments.fetch('path'), 'before_state' => patch.fetch(:before_digest),
           'after_digest' => Digest::SHA256.hexdigest(patch.fetch(:after_content))}.freeze
        when 'create_file'
          {'path' => normalized_arguments.fetch('path'), 'before_state' => 'absent',
           'after_digest' => normalized_arguments.fetch('expected_sha256'),
           'after_mode' => normalized_arguments.fetch('mode').to_i(8)}.freeze
        else
          {}.freeze
        end
      end

      def preview(name, arguments)
        normalized_name = String(name)
        normalized_arguments = validate(normalized_name, arguments)
        case normalized_name
        when 'apply_patch'
          patch = patch_operations.prepare(patch_operations.resolved_arguments(normalized_arguments))
          patch_operations.render_diff(normalized_arguments.fetch('path'), patch)
        when 'run_check'
          argv = checks.fetch(normalized_arguments.fetch('name'))
          "$ #{argv.map { |entry| CheckRunner.shell_display(entry) }.join(' ')}"
        when 'create_file'
          CreationOperations.new(self).preview(normalized_arguments.fetch('path'), normalized_arguments.fetch('content'),
                                               normalized_arguments.fetch('mode'), normalized_arguments.fetch('expected_sha256'))
        else
          raise ToolError, "tool #{normalized_name.inspect} does not require approval"
        end
      end

      def reap_stale_staging(older_than: STAGING_STALE_SECONDS, now: Time.now)
        StagingReaper.new(@root).reap(older_than:, now:)
      end

      def stale_staging_files(older_than: STAGING_STALE_SECONDS, now: Time.now)
        StagingReaper.new(@root).stale_files(older_than:, now:)
      end

      private

      def run_read_tool(name, arguments)
        operations = ReadOperations.new(self)
        case name
        when 'read_file' then operations.read_file(arguments)
        when 'list_directory' then operations.list_directory(arguments)
        when 'search_text' then operations.search_text(arguments)
        when 'glob' then operations.glob(arguments)
        end
      end

      attr_reader :catalog

      def assign_catalog(catalog)
        @catalog = catalog
        @checks = catalog.checks
        @check_safeties = catalog.check_safeties
        @allowed_tools = catalog.allowed_tools
        @descriptions = catalog.descriptions
        @catalog_digest = catalog.catalog_digest
        @prompt_surface_digest = catalog.prompt_surface_digest
      end

      def validate_options(allow_changes, check_timeout, skills)
        unless allow_changes == true || allow_changes == false
          raise ArgumentError, 'allow_changes must be true or false'
        end
        unless check_timeout.is_a?(Numeric) && check_timeout.positive? && check_timeout <= 600
          raise ArgumentError, 'check_timeout must be between 0 and 600 seconds'
        end
        raise ArgumentError, 'skills must be a Tamoz::Skills::SkillSnapshot' unless skills.is_a?(Tamoz::Skills::SkillSnapshot)
      end

      def patch_operations = PatchOperations.new(self)
      def prepare_patch(arguments) = patch_operations.prepare(arguments)
      def render_diff(path, patch) = patch_operations.render_diff(path, patch)

      def load_skill(arguments) = render_skill(arguments.fetch('skill'))

      def read_skill_resource(arguments)
        record = @skill_catalog.resolve(arguments.fetch('skill'))
        path = arguments.fetch('path')
        Tamoz::Skills.render_resource(record, path, Tamoz::Skills.read_resource(record, path))
      end

      def resolve(raw_path, type:, allow_symlinks: true)
        allow_symlinks ? @path_resolver.resolve(raw_path, type:) : @path_resolver.resolve_without_symlinks(raw_path, type:)
      end

      def validate_create_path!(raw_path) = @path_resolver.validate_create_path!(raw_path)
    end
  end
end
