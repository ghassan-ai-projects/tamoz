# frozen_string_literal: true

module Tamoz
  module Agent
    class Profile
      # The optional `work` section: the skill an agent runs (pinned by tree digest) and one work turn's limits.
      class WorkValidator
        KEYS = %w[skill max_model_calls max_tool_calls max_seconds].freeze
        SKILL_KEYS = %w[name digest].freeze
        SKILL_NAME = /\A(?!.*--)[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?\z/
        DIGEST = /\Asha256:[0-9a-f]{64}\z/

        def self.call(hash, path) = new(path).call(hash['work'])

        def initialize(path)
          @path = path
        end

        def call(work)
          return if work.nil?
          raise ValidationError, "#{@path}: work must be a mapping" unless work.is_a?(Hash)

          reject_unknown!(work)
          skill!(work['skill']) if work.key?('skill')
          %w[max_model_calls max_tool_calls].each { |key| count!(key, work[key]) if work.key?(key) }
          count!('max_seconds', work['max_seconds']) unless work['max_seconds'].nil?
        end

        private

        def reject_unknown!(work)
          unknown = work.keys - KEYS
          raise ValidationError, "#{@path}: unknown work fields #{unknown.sort.inspect}" unless unknown.empty?
        end

        def skill!(skill)
          unless skill.is_a?(Hash) && skill.keys.sort == SKILL_KEYS.sort
            raise ValidationError, "#{@path}: work.skill must have exactly name and digest"
          end
          unless SKILL_NAME.match?(String(skill['name']))
            raise ValidationError,
                  "#{@path}: work.skill.name is not a skill name"
          end
          return if DIGEST.match?(String(skill['digest']))

          raise ValidationError,
                "#{@path}: work.skill.digest must be sha256:<64 hex>"
        end

        def count!(key, value)
          return if value.is_a?(Integer) && value.positive?

          raise ValidationError, "#{@path}: work.#{key} must be a positive integer"
        end
      end
    end
  end
end
