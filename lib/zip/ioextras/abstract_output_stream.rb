# frozen_string_literal: true

require_relative 'fake_io'
require_relative 'record_separator'

module Zip
  module IOExtras # :nodoc:
    # Implements many of the output convenience methods of IO.
    # relies on <<
    module AbstractOutputStream # :nodoc:
      include FakeIO

      def write(data)
        self << data
        data.to_s.bytesize
      end

      def print(*params)
        self << params.join

        # Deflate doesn't like `nil`s or empty strings!
        separator = RecordSeparator.output
        self << separator unless separator.nil? || separator.empty?

        nil
      end

      def printf(a_format_string, *params)
        self << format(a_format_string, *params)
        nil
      end

      def putc(an_object)
        self << case an_object
                when Integer
                  (an_object & 0xff).chr
                when String
                  an_object[0, 1]
                else
                  raise TypeError, 'putc: Only Integer and String supported'
                end
        an_object
      end

      def puts(*params)
        params << "\n" if params.empty?
        params.flatten.each do |element|
          val = element.to_s
          self << val
          self << "\n" unless val[-1, 1] == "\n"
        end
      end
    end
  end
end
