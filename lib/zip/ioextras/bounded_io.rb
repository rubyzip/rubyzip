# frozen_string_literal: true

module Zip
  # Reads no more than a set number of bytes from an IO, so that reading an
  # entry's data can never run on into the rest of the archive.
  class BoundedIo # :nodoc:all
    def initialize(io, size)
      @io = io
      @bytes_remaining = size
    end

    # Reads up to `maxlen` bytes, or all of the bytes that remain if it is
    # nil. As with `IO#read`, returns nil at the end, unless `maxlen` is nil
    # or zero, in which case it returns an empty string.
    def read(maxlen = nil)
      return (maxlen.nil? || maxlen.zero? ? ''.b : nil) unless @bytes_remaining.positive?

      length = maxlen.nil? ? @bytes_remaining : [maxlen, @bytes_remaining].min
      data = @io.read(length)
      @bytes_remaining -= data.bytesize unless data.nil?
      data
    end

    def eof?
      !@bytes_remaining.positive? || @io.eof?
    end
  end
end
