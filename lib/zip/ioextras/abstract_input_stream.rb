# frozen_string_literal: true

require_relative 'fake_io'

module Zip
  module IOExtras # :nodoc:
    # Implements many of the convenience methods of IO
    # such as gets, getc, read, readline and readlines
    # depends on: input_finished?, produce_input and read
    module AbstractInputStream # rubocop:disable Metrics/ModuleLength
      include Enumerable
      include FakeIO

      # Creates a new input stream wrapper.
      #
      # This method accepts the standard IO encoding options:
      # `external_encoding:`, `internal_encoding:` and `encoding:`.
      def initialize(**opts)
        super
        @lineno            = 0
        @pos               = 0
        @output_buffer     = +''.b
        @output_buffer_pos = 0
      end

      # Returns (or sets) the current line number in the decompressed
      # (possibly decrypted) data stream. See the Line Number documentation
      # for the IO class for more information.
      attr_accessor :lineno

      # Returns the current position (in bytes) in the decompressed (possibly
      # decrypted) data stream.
      attr_reader :pos

      # Reads bytes from the stream decompressed (possibly decrypted) data
      # stream. If `maxlen` is `nil`, reads all bytes; otherwise, reads up to
      # `maxlen` bytes. If `maxlen` is zero, returns an empty string.
      #
      # Returns a string (either a new string or the given `out_string`)
      # containing the bytes read. The string's encoding is the unchanged
      # encoding of `out_string`, if `out_string` is given; `ASCII-8BIT`,
      # otherwise.
      def read(maxlen = nil, out_string = nil) # rubocop:disable Metrics/PerceivedComplexity,Metrics/CyclomaticComplexity
        if eof?
          out_string&.clear
          return maxlen.nil? || maxlen.zero? ? out_string || '' : nil
        end

        buffered = @output_buffer.bytesize - @output_buffer_pos
        tbuf = if buffered > 0
                 if maxlen && maxlen <= buffered
                   consume_buffer(maxlen)
                 else
                   maxlen -= buffered if maxlen
                   rbuf = produce_input(maxlen)
                   compact_output_buffer
                   out = @output_buffer
                   out << rbuf if rbuf
                   @output_buffer = +''.b
                   out
                 end
               else
                 produce_input(maxlen)
               end

        if tbuf.nil? || tbuf.empty?
          out_string&.clear
          return nil if maxlen&.positive?

          return out_string || ''
        end

        @pos += tbuf.length

        if out_string.nil?
          tbuf.force_encoding(@internal_encoding || @external_encoding)
        else
          encoding = out_string.encoding
          out_string.replace(tbuf).force_encoding(encoding)
        end
      end

      # Reads and returns all remaining lines from the stream. See the Line IO
      # documentation in the IO class for more information.
      #
      # With no arguments given, returns lines as determined by line
      # separator `$/`, or `nil` if none.
      #
      # With only string argument `sep` given, returns lines as
      # determined by line separator `sep`, or `nil` if none. See the
      # Line Separator documentation in the IO class for more information.
      # The two special values for `sep` (`nil` and `""`) are honoured.
      #
      # With only integer argument `limit` given, limits the number of bytes
      # in each line; see the Line Limit documentation in the IO class for more
      # information.
      #
      # With arguments `sep` and `limit` given, combines the two behaviors.
      #
      # Optional keyword argument `chomp` specifies whether line separators
      # are to be omitted.
      def readlines(sep = $INPUT_RECORD_SEPARATOR, limit = nil, chomp: false)
        each(sep, limit, chomp: chomp).to_a
      end

      # Reads and returns a line from the stream. See the Line IO
      # documentation in the IO class for more information.
      #
      # With no arguments given, returns the next line as determined by line
      # separator `$/`, or `nil` if none.
      #
      # With only string argument `sep` given, returns the next line as
      # determined by line separator `sep`, or `nil` if none. See the
      # Line Separator documentation in the IO class for more information.
      # The two special values for `sep` (`nil` and `""`) are honoured.
      #
      # With only integer argument `limit` given, limits the number of bytes
      # in the line; see the Line Limit documentation in the IO class for more
      # information.
      #
      # With arguments `sep` and `limit` given, combines the two behaviors.
      #
      # Optional keyword argument `chomp` specifies whether line separators
      # are to be omitted.
      def gets(sep = $INPUT_RECORD_SEPARATOR, limit = nil, chomp: false) # rubocop:disable Metrics/AbcSize,Metrics/CyclomaticComplexity,Metrics/PerceivedComplexity,Metrics/MethodLength
        if sep.nil?
          return nil if eof?

          @lineno = @lineno.next
          return read(limit)
        end

        if sep.respond_to?(:to_int)
          limit = sep.to_int
          sep   = $INPUT_RECORD_SEPARATOR
        elsif sep&.empty?
          sep = "#{$INPUT_RECORD_SEPARATOR}#{$INPUT_RECORD_SEPARATOR}"
        end

        encoding = @internal_encoding || @external_encoding

        buffer_index = @output_buffer_pos
        while (sep_index = index_in_output_buffer(sep, buffer_index)).nil?
          available = @output_buffer.bytesize - @output_buffer_pos
          break if limit && available >= limit

          if input_finished?
            return nil if available.zero?

            @lineno = @lineno.next
            @pos += available
            compact_output_buffer
            return @output_buffer.slice!(0..).force_encoding(encoding)
          end

          compact_output_buffer
          buffer_index = [@output_buffer.bytesize - sep.bytesize, 0].max
          @output_buffer << produce_input
        end

        cut_length = if sep_index
                       sep_len = sep_index - @output_buffer_pos + sep.bytesize
                       limit && limit < sep_len ? limit : sep_len
                     else
                       limit || (@output_buffer.bytesize - @output_buffer_pos)
                     end
        @lineno = @lineno.next
        @pos += cut_length
        data = consume_buffer(cut_length)
        data&.chomp!(sep) if chomp
        data&.force_encoding(encoding)
      end

      def ungetc(byte) # :nodoc:
        return if byte.nil?

        compact_output_buffer
        # Strings are pushed back whole. Preserve byte values for binary streams,
        # and encode larger integer code points as UTF-8 characters.
        bytes = if byte.kind_of?(Integer)
                  encoding = @internal_encoding || (byte > 255 ? Encoding::UTF_8 : Encoding::ASCII_8BIT)
                  byte.chr(encoding)
                else
                  byte.b
                end
        @output_buffer = bytes.b + @output_buffer.b
        @pos = [@pos - bytes.bytesize, 0].max
      end

      def flush # :nodoc:
        compact_output_buffer
        @output_buffer.slice!(0..)
      end

      # Reads a line as with #gets, but raises `EOFError` if already at
      # end-of-stream.
      #
      # Optional keyword argument `chomp` specifies whether line separators
      # are to be omitted.
      def readline(sep = $INPUT_RECORD_SEPARATOR, limit = nil, chomp: false)
        raise EOFError if eof?

        gets(sep, limit, chomp: chomp)
      end

      # Calls the block with each remaining line read from the stream.
      # Does nothing if already at end-of-stream. See the Line IO
      # documentation in the IO class for more information.
      #
      # With no arguments given, reads lines as determined by line separator
      # `$/`. With only string argument `sep` given, reads lines as determined
      # by line separator `sep`. See the Line Separator documentation in the
      # IO class for more information. The two special values for `sep`
      # (`nil` and `""`) are honoured.
      #
      # With only integer argument `limit` given, limits the number of bytes
      # in each line; see the Line Limit documentation in the IO class for
      # more information.
      #
      # With arguments `sep` and `limit` given, combines the two behaviors.
      #
      # Optional keyword argument `chomp` specifies whether line separators
      # are to be omitted.
      #
      # Returns an `Enumerator` if no block is given.
      def each(sep = $INPUT_RECORD_SEPARATOR, limit = nil, chomp: false)
        return to_enum(:each, sep, limit, chomp: chomp) unless block_given?

        line_limit = sep.respond_to?(:to_int) ? sep.to_int : limit
        raise ArgumentError, 'invalid limit: 0 for each_line' if line_limit&.zero?

        while (line = gets(sep, limit, chomp: chomp))
          yield line
        end
      end

      alias each_line each

      # Returns `true` if the stream is positioned at its end, `false`
      # otherwise. See Position documentation in the IO class for more
      # information.
      def eof?
        @output_buffer_pos >= @output_buffer.bytesize && input_finished?
      end

      # Alias for compatibility. Remove for version 4.
      alias eof eof? # :nodoc:

      private

      def index_in_output_buffer(sep, start)
        @output_buffer.index(sep, start)
      rescue Encoding::CompatibilityError
        raise if @output_buffer_pos.zero?

        compact_output_buffer
        @output_buffer.force_encoding(@output_buffer.encoding)
        @output_buffer.index(sep, 0)
      end

      def consume_buffer(length)
        if @output_buffer_pos.zero? &&
           @output_buffer.encoding != Encoding::ASCII_8BIT && !@output_buffer.ascii_only?
          return @output_buffer.slice!(0, length)
        end

        data = @output_buffer.byteslice(@output_buffer_pos, length)
        @output_buffer_pos += data.bytesize if data
        if @output_buffer_pos >= @output_buffer.bytesize
          @output_buffer.clear
          @output_buffer_pos = 0
        end
        data
      end

      def compact_output_buffer
        return unless @output_buffer_pos > 0

        @output_buffer.slice!(0, @output_buffer_pos)
        @output_buffer_pos = 0
      end
    end
  end
end
