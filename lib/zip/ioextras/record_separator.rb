# frozen_string_literal: true

module Zip
  module IOExtras # :nodoc:
    # The separators to read and write with when none is given. In a Ractor
    # other than the main one these are always Ruby's defaults, since not
    # every version of Ruby lets that read `$/` and `$\`.
    module RecordSeparator # :nodoc:
      class << self
        # The separator to read lines with: `$/`, a newline by default.
        def input
          main_ractor? ? $INPUT_RECORD_SEPARATOR : "\n"
        end

        # The separator for `print` to end with: `$\`, `nil` by default.
        def output
          $OUTPUT_RECORD_SEPARATOR if main_ractor?
        end

        private

        def main_ractor?
          !defined?(::Ractor) || ::Ractor.current == ::Ractor.main
        end
      end
    end
  end
end
