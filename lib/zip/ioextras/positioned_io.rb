# frozen_string_literal: true

module Zip
  # Reads from an IO that others might also be reading from, or moving, by
  # keeping its own position and returning to it before every read.
  class PositionedIo # :nodoc:all
    def initialize(io)
      @io = io
      @pos = 0
    end

    # A duplicate of the IO might still share its position with the original,
    # but it does not matter if it does.
    def initialize_copy(other)
      super
      @io = @io.dup
    end

    def tell
      @pos
    end

    def seek(offset, whence = ::IO::SEEK_SET)
      @io.seek(@pos, ::IO::SEEK_SET) if whence == ::IO::SEEK_CUR
      @io.seek(offset, whence)
      @pos = @io.tell
      0
    end

    def read(...)
      @io.seek(@pos, ::IO::SEEK_SET)
      data = @io.read(...)
      @pos = @io.tell
      data
    end

    def eof?
      @io.seek(@pos, ::IO::SEEK_SET)
      @io.eof?
    end

    def close
      @io.close
    end
  end
end
