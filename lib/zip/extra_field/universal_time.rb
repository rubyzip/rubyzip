# frozen_string_literal: true

module Zip
  # Info-ZIP Additional timestamp field
  class ExtraField::UniversalTime < ExtraField::Generic # :nodoc:
    HEADER_ID = 'UT'
    register_map

    ATIME_MASK = 0b010
    CTIME_MASK = 0b100
    MTIME_MASK = 0b001

    # Times are stored as signed 32-bit integers.
    TIME_RANGE = (-(2**31)..((2**31) - 1))

    def initialize(binstr = nil)
      @ctime = nil
      @mtime = nil
      @atime = nil
      @flag  = 0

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

    def merge(binstr)
      return if binstr.empty?

      size, content = initial_parse(binstr)
      return if !size || size <= 0

      @flag, *times = content.unpack('Cl<l<l<')

      # Consume each flagged timestamp even when the central directory
      # already supplied its value, so the remaining fields stay aligned.
      mtime = times.shift unless @flag & MTIME_MASK == 0
      atime = times.shift unless @flag & ATIME_MASK == 0
      ctime = times.shift unless @flag & CTIME_MASK == 0

      @mtime ||= ::Zip::DOSTime.at(mtime) if mtime
      @atime ||= ::Zip::DOSTime.at(atime) if atime
      @ctime ||= ::Zip::DOSTime.at(ctime) if ctime
    end

    def ==(other)
      @mtime == other.mtime &&
        @atime == other.atime &&
        @ctime == other.ctime
    end

    def pack_for_local
      flag = packed_flag
      s = [flag].pack('C')
      s << [@mtime.to_i].pack('l<') unless flag & MTIME_MASK == 0
      s << [@atime.to_i].pack('l<') unless flag & ATIME_MASK == 0
      s << [@ctime.to_i].pack('l<') unless flag & CTIME_MASK == 0
      s
    end

    def pack_for_c_dir
      flag = packed_flag
      s = [flag].pack('C')
      s << [@mtime.to_i].pack('l<') unless flag & MTIME_MASK == 0
      s
    end

    private

    # Leave out times that do not fit, rather than letting them wrap, so that
    # the modification time is read from the DOS fields instead.
    def packed_flag
      flag = @flag
      flag &= ~MTIME_MASK unless TIME_RANGE.cover?(@mtime.to_i)
      flag &= ~ATIME_MASK unless TIME_RANGE.cover?(@atime.to_i)
      flag &= ~CTIME_MASK unless TIME_RANGE.cover?(@ctime.to_i)
      flag
    end
  end
end
