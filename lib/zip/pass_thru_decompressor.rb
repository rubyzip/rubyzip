# frozen_string_literal: true

module Zip
  class PassThruDecompressor < Decompressor # :nodoc:all
    def initialize(*args)
      super
      @read_so_far = 0
      @eof = false
    end

    def read(maxlen = nil)
      return (maxlen.nil? || maxlen.zero? ? '' : nil) if eof?

      length = [maxlen, decompressed_size - @read_so_far].compact.min
      data = input_stream.read(length)

      # As with `IO#read`, a short read means that there is no more data.
      @eof = data.nil? || data.bytesize < length
      @read_so_far += data.bytesize if data
      data
    end

    def eof?
      @eof || @read_so_far >= decompressed_size
    end

    # Alias for compatibility. Remove for version 4.
    alias eof eof?
  end

  ::Zip::Decompressor.register(::Zip::COMPRESSION_METHOD_STORE, ::Zip::PassThruDecompressor)
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
