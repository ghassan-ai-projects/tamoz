# frozen_string_literal: true

module Tamoz
  module Approval
    # The one spelling of a request target that policy globs are matched against.
    module TargetPath
      module_function

      def canonical(target, workspace_root)
        absolute = File.absolute_path(target.to_s, workspace_root)
        File.exist?(absolute) ? File.realpath(absolute) : absolute
      end
    end

    private_constant :TargetPath
  end
end
