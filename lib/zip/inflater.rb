# frozen_string_literal: true

module Zip
  class Inflater < Decompressor # :nodoc:all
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
        @zlib_inflater.inflate(input_stream.read(Zip.inflater_chunk_size))
      rescue Zlib::BufError
        raise if retried >= 5 # how many times should we retry?

        retried += 1
        retry
      end
    rescue Zlib::Error => e
      raise ::Zip::DecompressionError, e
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
