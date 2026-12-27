# frozen_string_literal: true

module Zip
  class Inflater < Decompressor # :nodoc:all
    # A byte that is not part of the entry, for zlib implementations that must
    # look ahead past the end of a stream before they report that it is done.
    LOOKAHEAD_BYTE = "\0".b.freeze

    def initialize(*args)
      super

      @buffer = +''.b
      @zlib_inflater = ::Zlib::Inflate.new(-Zlib::MAX_WBITS)
    end

    def read(maxlen = nil)
      return (maxlen.nil? || maxlen.zero? ? '' : nil) if eof?

      while maxlen.nil? || (@buffer.bytesize < maxlen)
        break if input_finished?

        @buffer << produce_input
      end

      # Entries can declare sizes that are too large to be used as an index.
      @buffer.slice!(0, [maxlen, @buffer.bytesize].compact.min)
    end

    def eof?
      # The inflater only finds out that it has finished when it reads the end
      # of the compressed data, so read on until there is data or it is done.
      @buffer << produce_input while @buffer.empty? && !input_finished?

      @buffer.empty?
    end

    # Alias for compatibility. Remove for version 4.
    alias eof eof?

    private

    def produce_input
      retried = 0
      begin
        input = input_stream.read(Zip.inflater_chunk_size)
        return finish_input if input.nil?

        @zlib_inflater.inflate(input)
      rescue Zlib::BufError
        raise if retried >= 5 # how many times should we retry?

        retried += 1
        retry
      end
    rescue Zlib::Error => e
      raise ::Zip::DecompressionError, e
    end

    # The input has run out before the inflater has seen the end of its
    # stream. Some zlib implementations (JRuby's, for one) only report that a
    # stream has finished once they can see past its last byte, so offer them
    # a byte that is not part of the entry. The stream is only complete if it
    # finishes without consuming that byte; otherwise the data is truncated.
    def finish_input
      consumed = @zlib_inflater.total_in
      output = begin
        @zlib_inflater.inflate(LOOKAHEAD_BYTE)
      rescue Zlib::Error
        nil
      end
      return output if output && @zlib_inflater.finished? && @zlib_inflater.total_in == consumed

      raise ::Zip::DecompressionError, ::Zlib::BufError.new('buffer error')
    end

    def input_finished?
      @zlib_inflater.finished?
    end
  end

  ::Zip::Decompressor.register(::Zip::COMPRESSION_METHOD_DEFLATE, ::Zip::Inflater)
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
