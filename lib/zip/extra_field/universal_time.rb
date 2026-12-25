# frozen_string_literal: true

module Zip
  # Info-ZIP Additional timestamp field
  class ExtraField::UniversalTime < ExtraField::Generic # :nodoc:
    HEADER_ID = 'UT'
    register_map

    ATIME_MASK = 0b010
    CTIME_MASK = 0b100
    MTIME_MASK = 0b001

    TIME_MASK = MTIME_MASK | ATIME_MASK | CTIME_MASK

    # Times are stored as signed 32-bit integers.
    TIME_RANGE = (-(2**31)..((2**31) - 1))

    def initialize(binstr = nil)
      @ctime = nil
      @mtime = nil
      @atime = nil
      @flag  = 0

      # The flags from the first record parsed, to check other headers.
      @parsed_flag = nil
      @malformed = false

      merge(binstr) unless binstr.nil?
    end

    attr_reader :atime, :ctime, :mtime, :flag

    def atime=(time)
      @flag = time.nil? ? @flag & ~ATIME_MASK : @flag | ATIME_MASK
      @atime = time
    end

    def ctime=(time)
      @flag = time.nil? ? @flag & ~CTIME_MASK : @flag | CTIME_MASK
      @ctime = time
    end

    def mtime=(time)
      @flag = time.nil? ? @flag & ~MTIME_MASK : @flag | MTIME_MASK
      @mtime = time
    end

    # Both headers are parsed in the same way: the flags, then each flagged
    # timestamp in order, for as long as the data lasts. A central directory
    # header only carries the modification time, so the other times may be
    # missing even though they are flagged.
    def merge(binstr)
      return if binstr.empty?

      size, content = initial_parse(binstr)
      if !size || size <= 0 || content.empty?
        @malformed = true
        return
      end

      # Any missing timestamps unpack as nil.
      flag, *times = content.unpack('Cl<l<l<')
      merge_flag(flag)

      # Consume each flagged timestamp even when another header already
      # supplied its value, so the remaining fields stay aligned.
      mtime = times.shift unless flag & MTIME_MASK == 0
      atime = times.shift unless flag & ATIME_MASK == 0
      ctime = times.shift unless flag & CTIME_MASK == 0

      @mtime = merge_time(@mtime, mtime)
      @atime = merge_time(@atime, atime)
      @ctime = merge_time(@ctime, ctime)
      @flag = flag
    end

    # A field is valid if it holds everything needed to write both the local
    # and central directory headers, and whatever was parsed is consistent.
    # The access and creation times are only in the local header, so they
    # are not needed, but the modification time is if the flags claim one.
    def valid?
      return false if @malformed

      @flag & MTIME_MASK == 0 || !@mtime.nil?
    end

    def ==(other)
      @mtime == other.mtime &&
        @atime == other.atime &&
        @ctime == other.ctime
    end

    def pack_for_local
      flag = present_flag
      s = [flag].pack('C')
      s << [@mtime.to_i].pack('l<') unless flag & MTIME_MASK == 0
      s << [@atime.to_i].pack('l<') unless flag & ATIME_MASK == 0
      s << [@ctime.to_i].pack('l<') unless flag & CTIME_MASK == 0
      s
    end

    def pack_for_c_dir
      flag = present_flag
      s = [flag].pack('C')
      s << [@mtime.to_i].pack('l<') unless flag & MTIME_MASK == 0
      s
    end

    private

    # The flags in both headers should describe the local header, but some
    # archivers only flag the times present in the central directory header.
    # The central directory header is parsed first, so its flags may be a
    # subset of the local header's, but must not claim any more times.
    def merge_flag(flag)
      if @parsed_flag.nil?
        @parsed_flag = flag
      elsif @parsed_flag & TIME_MASK & ~flag != 0
        @malformed = true
      end
    end

    # Keep the first value seen for a timestamp. Compare whole seconds, as
    # DOSTime#== only compares to two seconds.
    def merge_time(current, seconds)
      return current if seconds.nil?
      return ::Zip::DOSTime.at(seconds) if current.nil?

      @malformed = true if current.to_i != seconds
      current
    end

    # The flags that describe the timestamps that are actually present. Leave
    # out times that do not fit, rather than letting them wrap, so that the
    # modification time is read from the DOS fields instead.
    def present_flag
      (writable?(@mtime) ? MTIME_MASK : 0) |
        (writable?(@atime) ? ATIME_MASK : 0) |
        (writable?(@ctime) ? CTIME_MASK : 0)
    end

    def writable?(time)
      !time.nil? && TIME_RANGE.cover?(time.to_i)
    end
  end
end
