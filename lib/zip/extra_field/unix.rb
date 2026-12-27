# frozen_string_literal: true

module Zip
  # Info-ZIP Extra for UNIX uid/gid
  class ExtraField::IUnix < ExtraField::Generic # :nodoc:
    HEADER_ID = 'Ux'
    register_map

    OWNER_SIZE = 4
    ID_RANGE = (0..0xFFFF) # UID and GID are stored in 16 bits.

    def initialize(binstr = nil)
      @uid = nil
      @gid = nil
      @malformed = false
      binstr && merge(binstr)
    end

    attr_accessor :uid, :gid

    def merge(binstr)
      return if binstr.empty?

      size, content = initial_parse(binstr)
      # size: 0 for central directory. 4 for local header. If only part of
      # the UID and GID is present, ignore them.
      return if !size || content.nil? || content.bytesize < OWNER_SIZE

      uid, gid = content.unpack('vv')
      @uid = merge_value(@uid, uid)
      @gid = merge_value(@gid, gid)
    end

    # A field is valid if it has both the UID and GID, which are needed in
    # the local header, they fit in 16 bits, and whatever was parsed is
    # consistent. The central directory header carries no data.
    def valid?
      return false if @malformed

      ID_RANGE.cover?(@uid) && ID_RANGE.cover?(@gid)
    end

    def ==(other)
      @uid == other.uid && @gid == other.gid
    end

    def pack_for_local
      [@uid, @gid].pack('vv')
    end

    def pack_for_c_dir
      ''
    end
  end
end
