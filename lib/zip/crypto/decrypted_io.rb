# frozen_string_literal: true

module Zip
  class DecryptedIo # :nodoc:all
    CHUNK_SIZE = 32_768

    def initialize(io, decrypter, compressed_size)
      @io = io
      @decrypter = decrypter
      @bytes_remaining = compressed_size
      @buffer = +''.b
      # Ensures that integrity is only checked once,
      # even if read is called multiple times after the input has finished.
      @integrity_verified = false
    end

    def read(maxlen = nil)
      if eof?
        finish!
        return (maxlen.nil? || maxlen.zero? ? '' : nil)
      end

      while maxlen.nil? || (@buffer.bytesize < maxlen)
        break if input_finished?

        @buffer << produce_input
      end

      finish! if input_finished?

      @buffer.slice!(0...(maxlen || @buffer.bytesize))
    end

    # Consume any remaining encrypted data, without decrypting it for output,
    # and then verify the integrity of the whole entry. This must be called
    # once the consumer of this IO has decided that it has reached the end
    # of the entry (e.g. a decompressor has seen the end of its stream),
    # because that decision is based on data that is not covered by the
    # integrity check.
    #
    # Note that, when streaming, data from earlier reads will already have
    # been released before the integrity check is performed. Callers can
    # only rely on the integrity of the data once the end of the entry has
    # been reached without an error being raised.
    def finish!
      return if @integrity_verified

      produce_input until input_finished?
      @decrypter.check_integrity!(@io)
      @integrity_verified = true
    end

    private

    def eof?
      @buffer.empty? && input_finished?
    end

    def input_finished?
      !@bytes_remaining.positive?
    end

    def produce_input
      chunk_size = [@bytes_remaining, CHUNK_SIZE].min
      return '' unless chunk_size.positive?

      data = @io.read(chunk_size)
      raise Error, 'Truncated encrypted entry data' if data.nil? || data.bytesize < chunk_size

      @bytes_remaining -= chunk_size
      @decrypter.decrypt(data)
    end
  end
end
