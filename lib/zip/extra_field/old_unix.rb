# frozen_string_literal: true

module Zip
  # Old Info-ZIP Extra for UNIX uid/gid and file timestamps
  class ExtraField::OldUnix < ExtraField::Generic # :nodoc:
    HEADER_ID = 'UX'
    register_map

    TIMES_SIZE = 8
    OWNER_SIZE = 4
    ID_RANGE = (0..0xFFFF) # UID and GID are stored in 16 bits.

    def initialize(binstr = nil)
      @uid = nil
      @gid = nil
      @atime = nil
      @mtime = nil
      @malformed = false
      binstr && merge(binstr)
    end

    attr_accessor :uid, :gid, :atime, :mtime

    def merge(binstr)
      return if binstr.empty?

      size, content = initial_parse(binstr)
      # size: 8 for central directory. 8 or 12 for local header, as the UID
      # and GID are optional there. The times must always be present.
      if !size || content.nil? || content.bytesize < TIMES_SIZE
        @malformed = true
        return
      end

      atime, mtime = content.unpack('VV')
      @atime = merge_value(@atime, atime)
      @mtime = merge_value(@mtime, mtime)

      # UID and GID are either both present or both absent. If only part of
      # them is present, ignore them and keep the times.
      return unless content.bytesize >= TIMES_SIZE + OWNER_SIZE

      uid, gid = content[TIMES_SIZE, OWNER_SIZE].unpack('vv')
      @uid = merge_value(@uid, uid)
      @gid = merge_value(@gid, gid)
    end

    # A field is valid if it has both of its timestamps, which are needed in
    # both headers, and whatever was parsed is consistent. The UID and GID
    # are optional, but if both are set they must fit in 16 bits.
    def valid?
      return false if @malformed || @atime.nil? || @mtime.nil?
      return true if @uid.nil? || @gid.nil?

      ID_RANGE.cover?(@uid) && ID_RANGE.cover?(@gid)
    end

    def ==(other)
      @uid == other.uid &&
        @gid == other.gid &&
        @atime == other.atime &&
        @mtime == other.mtime
    end

    # The UID and GID are optional in the local header, so only write them if
    # we have both. The timestamps must be present for the layout to be valid.
    def pack_for_local
      s = pack_for_c_dir
      s << [@uid, @gid].pack('vv') if !s.empty? && @uid && @gid
      s
    end

    def pack_for_c_dir
      [@atime, @mtime].pack('VV')
    end
  end
end
