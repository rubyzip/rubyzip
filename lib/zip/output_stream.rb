# frozen_string_literal: true

require 'forwardable'

##
module Zip
  # ZipOutputStream is the basic class for writing zip files. It is
  # possible to create a ZipOutputStream object directly, passing
  # the zip file name to the constructor, but more often than not
  # the ZipOutputStream will be obtained from a ZipFile (perhaps using the
  # ZipFileSystem interface) object for a particular entry in the zip
  # archive.
  #
  # A ZipOutputStream inherits IOExtras::AbstractOutputStream in order
  # to provide an IO-like interface for writing to a single zip
  # entry. Beyond methods for mimicking an IO-object it contains
  # the method put_next_entry that closes the current entry
  # and creates a new.
  #
  # Please refer to ZipInputStream for example code.
  #
  # java.util.zip.ZipOutputStream is the original inspiration for this
  # class.
  class OutputStream
    extend Forwardable
    include ::Zip::IOExtras::AbstractOutputStream

    def_delegators :@cdir, :comment, :comment=

    # Opens the indicated zip file. If a file with that name already
    # exists it will be overwritten.
    def initialize(file_name, stream: false, encrypter: nil, suppress_extra_fields: false, **opts)
      super(**opts)
      @file_name = file_name
      @output_stream = if stream
                         iostream = Zip::RUNNING_ON_WINDOWS ? @file_name : @file_name.dup
                         iostream.reopen(@file_name)
                         iostream.rewind
                         iostream
                       else
                         ::File.new(@file_name, 'wb')
                       end
      @cdir = ::Zip::CentralDirectory.new
      @compressor = ::Zip::NullCompressor.instance
      @encrypter = encrypter || ::Zip::NullEncrypter.new
      @suppress_extra_fields = suppress_extra_fields
      @closed = false
      @current_entry = nil
      @raw_source_path = nil
      @raw_source_io = nil
    end

    class << self
      # Same as #initialize but if a block is passed the opened
      # stream is passed to the block and closed when the block
      # returns.
      def open(file_name, encrypter: nil, suppress_extra_fields: false, **opts)
        unless block_given?
          return new(
            file_name,
            encrypter:             encrypter,
            suppress_extra_fields: suppress_extra_fields,
            **opts
          )
        end

        zos = new(file_name, stream: false, encrypter: encrypter,
                  suppress_extra_fields: suppress_extra_fields, **opts)
        yield zos
      ensure
        zos.close if zos
      end

      # Same as #open but writes to a filestream instead
      def write_buffer(io = ::StringIO.new, encrypter: nil, suppress_extra_fields: false, **opts)
        io.binmode if io.respond_to?(:binmode)
        zos = new(io, stream: true, encrypter: encrypter,
                  suppress_extra_fields: suppress_extra_fields, **opts)
        yield zos
        zos.close_buffer
      end
    end

    # Closes the stream and writes the central directory to the zip file
    def close
      return if @closed

      finalize_current_entry
      update_local_headers
      @cdir.write_to_stream(@output_stream, suppress_extra_fields: @suppress_extra_fields)
      @output_stream.close
      @closed = true
    end

    # Closes the stream and writes the central directory to the zip file
    def close_buffer
      return @output_stream if @closed

      finalize_current_entry
      update_local_headers
      @cdir.write_to_stream(@output_stream, suppress_extra_fields: @suppress_extra_fields)
      @closed = true
      @output_stream.flush
      @output_stream
    end

    # Closes the current entry and opens a new for writing.
    # +entry+ can be a ZipEntry object or a string.
    #
    # Raises Zip::EntryExistsError if an entry with the same name has
    # already been written to this stream, unless
    # Zip.allow_duplicate_entry_names is on.
    def put_next_entry(
      entry_name, comment = '', extra = ExtraField.new,
      compression_method = Entry::DEFLATED, level = Zip.default_compression
    )
      raise Error, 'zip stream is closed' if @closed

      new_entry =
        if entry_name.kind_of?(Entry) || entry_name.kind_of?(StreamableStream)
          entry_name
        else
          Entry.new(
            @file_name, entry_name.to_s, comment: comment, extra: extra,
            compression_method: compression_method, compression_level: level
          )
        end

      init_next_entry(new_entry)
      @current_entry = new_entry
    end

    def copy_raw_entry(entry) # :nodoc:
      entry = entry.dup
      raise Error, 'zip stream is closed' if @closed
      raise Error, 'entry is not a ZipEntry' unless entry.kind_of?(Entry)

      finalize_current_entry
      check_duplicate_name(entry, 'copy_raw_entry')
      @cdir << entry
      src_pos = entry.local_header_offset
      # The local header has the CRC and sizes, so a data descriptor isn't needed. With
      # traditional encryption the flag also determines how the password is checked, so
      # keep it there and write a descriptor after the data.
      entry.gp_flags &= ~Entry::DATA_DESCRIPTOR_GPFLAG if !entry.encrypted? || entry.aes?
      entry.write_local_entry(@output_stream)
      @compressor = NullCompressor.instance
      if @raw_source_path && entry.zipfile == @raw_source_path
        @raw_source_io ||= ::File.open(@raw_source_path, 'rb')
        copy_raw_entry_data(entry, @raw_source_io, src_pos)
      else
        entry.get_raw_input_stream { |is| copy_raw_entry_data(entry, is, src_pos) }
      end
      entry.write_data_descriptor(@output_stream)
      @compressor = NullCompressor.instance
      @current_entry = nil
    end

    # Shares a single read handle for raw-copied entries belonging to
    # +source_path+ for the duration of the block.
    def with_raw_source(source_path) # :nodoc:
      return yield if source_path.respond_to?(:seek) && source_path.respond_to?(:read)

      prev_path = @raw_source_path
      prev_io = @raw_source_io
      @raw_source_path = source_path
      @raw_source_io = nil
      yield
    ensure
      @raw_source_io&.close
      @raw_source_path = prev_path
      @raw_source_io = prev_io
    end

    private

    def copy_raw_entry_data(entry, io, src_pos)
      io.seek(src_pos, IO::SEEK_SET)

      # Without a local header we cannot tell where the entry's data is, and it
      # has not been checked for overlaps with the data of other entries.
      if ::Zip::Entry.read_local_entry(io).nil?
        raise InvalidEntryError.new(entry.name, 'no valid local header found')
      end

      IOExtras.copy_stream_n(@output_stream, io, entry.compressed_size)
    end

    def finalize_current_entry
      return unless @current_entry

      finish
      @output_stream << @encrypter.trailer unless @current_entry.directory?
      @current_entry.compressed_size = @output_stream.tell -
                                       @current_entry.local_header_offset -
                                       @current_entry.calculate_local_header_size
      @current_entry.size = @compressor.size
      @current_entry.crc = @encrypter.crc(@compressor.crc)
      @current_entry.gp_flags |= @encrypter.gp_flags unless @current_entry.directory?
      @current_entry.write_data_descriptor(@output_stream)
      @current_entry = nil
      @compressor = ::Zip::NullCompressor.instance
    end

    def init_next_entry(entry)
      finalize_current_entry
      check_duplicate_name(entry, 'put_next_entry')
      @encrypter.prepare_entry(entry)
      # The encrypter sets this again if it writes a data descriptor.
      entry.gp_flags &= ~Entry::DATA_DESCRIPTOR_GPFLAG
      @cdir << entry
      entry.write_local_entry(@output_stream, suppress_extra_fields: @suppress_extra_fields)
      @encrypter.reset!
      @output_stream << @encrypter.header(entry.mtime) unless entry.directory?
      @compressor = get_compressor(entry)
    end

    def check_duplicate_name(entry, proc_name)
      return if Zip.allow_duplicate_entry_names
      return unless @cdir.include?(entry.name)

      raise EntryExistsError.new(proc_name, entry.name)
    end

    def get_compressor(entry)
      case entry.compression_method
      when Entry::DEFLATED
        ::Zip::Deflater.new(@output_stream, entry.compression_level, @encrypter)
      when Entry::STORED
        ::Zip::PassThruCompressor.new(@output_stream, @encrypter)
      else
        raise ::Zip::CompressionMethodError, entry.compression_method
      end
    end

    def update_local_headers
      pos = @output_stream.pos
      @cdir.each do |entry|
        @output_stream.pos = entry.local_header_offset
        entry.write_local_entry(@output_stream, suppress_extra_fields: @suppress_extra_fields,
                                                rewrite:               true)
      end
      @output_stream.pos = pos
    end

    protected

    def finish # :nodoc:
      @compressor.finish
    end

    public

    # Modeled after IO.<<
    def <<(data)
      @compressor << data
      self
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
