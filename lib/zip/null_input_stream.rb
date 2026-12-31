# frozen_string_literal: true

module Zip
  # An input stream that is always empty. This is what
  # `Zip::Entry#get_input_stream` returns for a directory.
  #
  # The module itself is the stream, so it must not hold any state.
  module NullInputStream # :nodoc:all
    extend ::Zip::IOExtras::AbstractInputStream

    class << self
      def eof?
        true
      end

      alias eof eof?
      alias sysread read

      def gets(*, **)
        nil
      end

      def lineno
        0
      end

      alias pos lineno
      alias size lineno

      def close; end

      def rewind; end
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
