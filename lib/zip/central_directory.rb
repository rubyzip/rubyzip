# frozen_string_literal: true

require 'forwardable'

require_relative 'dirtyable'

module Zip
  class CentralDirectory # :nodoc:
    extend Forwardable
    include Dirtyable

    END_OF_CD_SIG          = 0x06054b50
    ZIP64_END_OF_CD_SIG    = 0x06064b50
    ZIP64_EOCD_LOCATOR_SIG = 0x07064b50

    STATIC_EOCD_SIZE       = 22
    ZIP64_STATIC_EOCD_SIZE = 56
    ZIP64_EOCD_LOC_SIZE    = 20
    MAX_FILE_COMMENT_SIZE  = (1 << 16) - 1
    MAX_END_OF_CD_SIZE     =
      MAX_FILE_COMMENT_SIZE + STATIC_EOCD_SIZE + ZIP64_EOCD_LOC_SIZE

    attr_accessor :comment

    def_delegators :@entry_set,
                   :<<, :delete, :each, :entries, :find_entry, :glob,
                   :include?, :size

    mark_dirty :<<, :comment=, :delete

    def initialize(entries = EntrySet.new, comment = '') # :nodoc:
      super(dirty_on_create: false)
      @entry_set = entries.kind_of?(EntrySet) ? entries : EntrySet.new(entries)
      @comment   = comment
    end

    def read_from_stream(io)
      read_eocds(io)
      read_central_directory_entries(io)
    end

    def write_to_stream(io, suppress_extra_fields: false) # :nodoc:
      # The archive comment length is stored in a 16-bit field, so a longer
      # comment cannot be represented. Writing it anyway would produce an
      # archive whose end of central directory record cannot be found.
      if @comment && @comment.bytesize > MAX_FILE_COMMENT_SIZE
        raise Error,
              "Archive comment is too long (#{@comment.bytesize} bytes; " \
        "maximum is #{MAX_FILE_COMMENT_SIZE} bytes)"
      end

      cdir_offset = io.tell
      @entry_set.each do |entry|
        entry.write_c_dir_entry(io, suppress_extra_fields: suppress_extra_fields)
      end
      eocd_offset = io.tell
      cdir_size = eocd_offset - cdir_offset
      if Zip.write_zip64_support &&
         (cdir_offset > 0xFFFFFFFF || cdir_size > 0xFFFFFFFF || @entry_set.size > 0xFFFF)
        write_64_e_o_c_d(io, cdir_offset, cdir_size)
        write_64_eocd_locator(io, eocd_offset)
      end
      write_e_o_c_d(io, cdir_offset, cdir_size)
    end

    # Reads the End of Central Directory Record (and the Zip64 equivalent if
    # needs be) and returns the number of entries in the archive. This is a
    # convenience method that avoids reading in all of the entry data to get a
    # very quick entry count.
    def count_entries(io)
      read_eocds(io)
      @size
    end

    def ==(other) # :nodoc:
      return false unless other.kind_of?(CentralDirectory)

      @entry_set.entries.sort == other.entries.sort && comment == other.comment
    end

    private

    def write_e_o_c_d(io, offset, cdir_size) # :nodoc:
      tmp = [
        END_OF_CD_SIG,
        0, # @numberOfThisDisk
        0, # @numberOfDiskWithStartOfCDir
        @entry_set ? [@entry_set.size, 0xFFFF].min : 0,
        @entry_set ? [@entry_set.size, 0xFFFF].min : 0,
        [cdir_size, 0xFFFFFFFF].min,
        [offset, 0xFFFFFFFF].min,
        @comment ? @comment.bytesize : 0
      ]
      io << tmp.pack('VvvvvVVv')
      io << @comment
    end

    def write_64_e_o_c_d(io, offset, cdir_size) # :nodoc:
      tmp = [
        ZIP64_END_OF_CD_SIG,
        44, # size of zip64 end of central directory record (excludes signature and field itself)
        VERSION_MADE_BY,
        VERSION_NEEDED_TO_EXTRACT_ZIP64,
        0, # @numberOfThisDisk
        0, # @numberOfDiskWithStartOfCDir
        @entry_set ? @entry_set.size : 0, # number of entries on this disk
        @entry_set ? @entry_set.size : 0, # number of entries total
        cdir_size, # size of central directory
        offset # offset of start of central directory in its disk
      ]
      io << tmp.pack('VQ<vvVVQ<Q<Q<Q<')
    end

    def write_64_eocd_locator(io, zip64_eocd_offset)
      tmp = [
        ZIP64_EOCD_LOCATOR_SIG,
        0, # number of disk containing the start of zip64 eocd record
        zip64_eocd_offset, # offset of the start of zip64 eocd record in its disk
        1 # total number of disks
      ]
      io << tmp.pack('VVQ<V')
    end

    def unpack_64_e_o_c_d(buffer) # :nodoc:
      signature,
      _size_of_zip64_e_o_c_d,
      _version_made_by,
      _version_needed_for_extract,
      _number_of_this_disk,
      _number_of_disk_with_start_of_cdir,
      _total_number_of_entries_in_cdir_on_this_disk,
      @size,
      @cdir_size,
      @cdir_offset = buffer.unpack('VQ<vvVVQ<Q<Q<Q<')

      # In a damaged file the locator can point at anything, and a stray
      # signature can be too close to the locator to start a whole record.
      unless signature == ZIP64_END_OF_CD_SIG
        raise Error, 'Zip64 end of central directory signature not found'
      end
      if buffer.bytesize < ZIP64_STATIC_EOCD_SIZE
        raise Error, 'Zip64 end of central directory record is truncated'
      end

      validate_size!(@size, @cdir_size)
    end

    def unpack_64_eocd_locator(buffer) # :nodoc:
      _, # ZIP64_EOCD_LOCATOR_SIG. We know we have this at this point.
      _, zip64_eocd_offset, = buffer.unpack('VVQ<V')

      zip64_eocd_offset
    end

    # Unpack the EOCD and return a boolean indicating whether this header is
    # complete without needing Zip64 extensions.
    def unpack_e_o_c_d(buffer) # :nodoc:
      # A file that has been cut short can have the signature, but not the
      # rest of the record.
      if buffer.bytesize < STATIC_EOCD_SIZE
        raise Error, 'Zip end of central directory record is truncated'
      end

      _, # END_OF_CD_SIG. We know we have this at this point.
      number_of_this_disk,
      number_of_disk_with_start_of_cdir,
      total_number_of_entries_in_cdir_on_this_disk,
      @size,
      @cdir_size,
      @cdir_offset,
      comment_length = buffer.unpack('VvvvvVVv')

      complete = !([number_of_this_disk, number_of_disk_with_start_of_cdir,
                    total_number_of_entries_in_cdir_on_this_disk, @size].any?(0xFFFF) ||
                    @cdir_size == 0xFFFFFFFF || @cdir_offset == 0xFFFFFFFF)

      validate_size!(@size, @cdir_size) if complete

      @comment = if comment_length.positive?
                   buffer.slice(STATIC_EOCD_SIZE, comment_length)
                 else
                   ''
                 end

      complete
    end

    def read_central_directory_entries(io) # :nodoc:
      # `StringIO` doesn't raise `EINVAL` if you seek beyond the current end,
      # so we need to catch that *and* query `io#eof?` here. An offset that is
      # too big for `seek` to take at all (`RangeError`) is beyond the end too.
      eof = false
      begin
        io.seek(@cdir_offset, IO::SEEK_SET)
      rescue Errno::EINVAL, RangeError
        eof = true
      end
      raise Error, 'Zip consistency problem while reading central directory entry' if eof || io.eof?

      init_local_header_budget(io)

      local_entries = []
      last_entry_end = @cdir_offset
      @entry_set = EntrySet.new
      @size.times do
        entry = Entry.read_c_dir_entry(io)
        break unless entry

        # The Zip64 extra field only holds the offset if it doesn't fit in
        # the 32 bits available in the central directory header.
        offset = entry.extra[:zip64].relative_header_offset if entry.zip64?
        offset ||= entry.local_header_offset

        last_entry_end = io.tell
        io.seek(offset, IO::SEEK_SET)
        header_start, header_length, extra = read_local_header(io, offset)
        entry.read_extra_field(header_start.nil? ? '' : extra, local: true)
        io.seek(last_entry_end, IO::SEEK_SET)

        unless header_start.nil?
          local_entries << [header_start, header_start + header_length + entry.compressed_size]
        end

        @entry_set << entry
      end

      check_central_directory_extent(last_entry_end)
      check_for_overlapping_local_entries(local_entries)
    end

    # If the entries that were read do not fill the central directory exactly,
    # then there may be others that we have missed, and that other tools find.
    def check_central_directory_extent(last_entry_end)
      return if last_entry_end == @cdir_end && @cdir_offset + @cdir_size == @cdir_end

      raise Error, 'Zip consistency problem: entries do not match the central directory'
    end

    # In a well-formed archive each entry has its own local header and data,
    # and these never overlap. If they did, the same data could be read, and
    # inflated, once for each entry that points at it.
    def check_for_overlapping_local_entries(local_entries)
      local_entries.sort!
      local_entries.each_cons(2) do |(_, previous_end), (start, _)|
        next unless start < previous_end

        raise Error, 'Zip consistency problem: overlapping local entries'
      end
    end

    # In a well-formed archive local headers do not overlap, so the total
    # size of all of the local headers cannot be more than the size of the
    # archive itself. Track this while reading local headers so that a small
    # archive cannot cause the same data to be read and stored repeatedly.
    def init_local_header_budget(io)
      io_save = io.tell
      io.seek(0, IO::SEEK_END)
      @local_header_budget = io.tell
      io.seek(io_save, IO::SEEK_SET)
    end

    def consume_local_header_budget(length)
      @local_header_budget -= length
      return unless @local_header_budget.negative?

      raise Error, 'Zip consistency problem: local headers exceed archive size'
    end

    # Reads the local header at `offset`, and returns its start, its length
    # and its extra field. Returns nil if there is no local header there.
    def read_local_header(io, offset)
      head, n_len, e_len = read_local_static_header(io)

      # Skip a data descriptor in front of the header, as Entry#read_local_entry
      # does, so that the header which is read later is the one checked here.
      if head == ::Zip::SPLIT_FILE_SIGNATURE && offset.positive?
        offset += 16
        io.seek(offset, IO::SEEK_SET)
        head, n_len, e_len = read_local_static_header(io)
      end
      return unless head == ::Zip::LOCAL_ENTRY_SIGNATURE

      # Check before reading the extra field, so it is never allocated.
      header_length = ::Zip::LOCAL_ENTRY_STATIC_HEADER_LENGTH + n_len + e_len
      consume_local_header_budget(header_length)

      io.seek(n_len, IO::SEEK_CUR) # Skip over the entry name.
      [offset, header_length, io.read(e_len)]
    end

    # Returns the signature, name length and extra field length of the local
    # header at the current position, or nil if it is truncated.
    def read_local_static_header(io)
      buf = io.read(::Zip::LOCAL_ENTRY_STATIC_HEADER_LENGTH) || ''
      return unless buf.bytesize == ::Zip::LOCAL_ENTRY_STATIC_HEADER_LENGTH

      head, _, _, _, _, _, _, _, _, _, n_len, e_len = buf.unpack('VCCvvvvVVVvv')
      [head, n_len, e_len]
    end

    def read_eocds(io) # :nodoc:
      base_location, data = eocd_data(io)

      eocd_location = data.rindex([END_OF_CD_SIG].pack('V'))
      raise Error, 'Zip end of central directory signature not found' unless eocd_location

      complete = unpack_e_o_c_d(data.slice(eocd_location..-1))

      # The central directory ends where the end records start.
      @cdir_end = base_location + eocd_location

      # If there is a Zip64 EOCD locator then it is directly before the EOCD.
      zip64_eocd_locator = eocd_location - ZIP64_EOCD_LOC_SIZE
      unless zip64_eocd_locator >= 0 &&
             data.slice(zip64_eocd_locator, 4) == [ZIP64_EOCD_LOCATOR_SIG].pack('V')
        return if complete

        raise Error, 'Zip64 end of central directory locator signature expected but not found'
      end

      read_zip64_eocd(io, base_location, data, zip64_eocd_locator) unless complete
      check_zip64_eocds(
        io, base_location + zip64_eocd_locator,
        unpack_64_eocd_locator(data.slice(zip64_eocd_locator, ZIP64_EOCD_LOC_SIZE))
      )
    end

    def read_zip64_eocd(io, base_location, data, zip64_eocd_locator)
      # Do we already have the Zip64 EOCD in the data we've read?
      zip64_eocd_location = data.rindex([ZIP64_END_OF_CD_SIG].pack('V'), zip64_eocd_locator)

      zip64_eocd_data =
        if zip64_eocd_location
          # Yes.
          @cdir_end = base_location + zip64_eocd_location
          data.slice(zip64_eocd_location..zip64_eocd_locator)
        else
          # No. Read its location from the locator and then read it in.
          zip64_eocd_location = unpack_64_eocd_locator(
            data.slice(zip64_eocd_locator, ZIP64_EOCD_LOC_SIZE)
          )
          unless zip64_eocd_location
            raise Error, 'Zip64 end of central directory signature not found'
          end

          # A damaged locator can point anywhere, but there has to be room for
          # the whole record between where it points and the locator itself.
          zip64_eocd_size = base_location + zip64_eocd_locator - zip64_eocd_location
          if zip64_eocd_size < ZIP64_STATIC_EOCD_SIZE
            raise Error, 'Zip64 end of central directory signature not found'
          end

          # Only read the fixed part of the record, whatever the locator and
          # the record say about where it is and how big it is: we do not use
          # its extensible data, so there is no need to read any further.
          @cdir_end = zip64_eocd_location
          io.seek(zip64_eocd_location, IO::SEEK_SET)
          io.read(ZIP64_STATIC_EOCD_SIZE)
        end

      # Finally, unpack the Zip64 EOCD.
      unpack_64_e_o_c_d(zip64_eocd_data)
    end

    # Some tools find the Zip64 EOCD from its locator, and others look directly
    # before the locator. Some use it even if the EOCD does not need it. So any
    # Zip64 EOCD in either place must describe the same central directory as
    # the one that we use, or those tools could find different entries.
    def check_zip64_eocds(io, locator_location, declared_location)
      adjacent_location = locator_location - ZIP64_STATIC_EOCD_SIZE

      [declared_location, adjacent_location].uniq.each do |location|
        next unless location.between?(0, adjacent_location)

        io.seek(location, IO::SEEK_SET)
        signature, _, _, _, _, _, _, size, cdir_size, cdir_offset =
          io.read(ZIP64_STATIC_EOCD_SIZE).unpack('VQ<vvVVQ<Q<Q<Q<')
        next unless signature == ZIP64_END_OF_CD_SIG

        unless [size, cdir_size, cdir_offset] == [@size, @cdir_size, @cdir_offset]
          raise Error, 'Zip consistency problem: end of central directory records do not match'
        end

        @cdir_end = [@cdir_end, location].min
      end
    end

    def eocd_data(io)
      begin
        io.seek(-MAX_END_OF_CD_SIZE, IO::SEEK_END)
      rescue Errno::EINVAL
        io.seek(0, IO::SEEK_SET)
      end

      [io.tell, io.read]
    end

    def validate_size!(size, size_in_bytes)
      return if size * CDIR_ENTRY_STATIC_HEADER_LENGTH <= size_in_bytes

      error = EntryNumberMismatchError.new(size, size_in_bytes)
      raise error if Zip.validate_declared_number_of_entries

      warn error.message
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
