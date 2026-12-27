# frozen_string_literal: true

##
module Zip
  # InputStream is the basic class for reading zip entries in a
  # zip file. It is possible to create a InputStream object directly,
  # passing the zip file name to the constructor, but more often than not
  # the InputStream will be obtained from a File (perhaps using the
  # ZipFileSystem interface) object for a particular entry in the zip
  # archive.
  #
  # A InputStream inherits IOExtras::AbstractInputStream in order
  # to provide an IO-like interface for reading from a single zip
  # entry. Beyond methods for mimicking an IO-object it contains
  # the method get_next_entry for iterating through the entries of
  # an archive. get_next_entry returns a Entry object that describes
  # the zip entry the InputStream is currently reading from.
  #
  # Example that creates a zip archive with ZipOutputStream and reads it
  # back again with a InputStream.
  #
  #   require 'zip'
  #
  #   Zip::OutputStream.open("my.zip") do |io|
  #
  #     io.put_next_entry("first_entry.txt")
  #     io.write "Hello world!"
  #
  #     io.put_next_entry("adir/first_entry.txt")
  #     io.write "Hello again!"
  #   end
  #
  #
  #   Zip::InputStream.open("my.zip") do |io|
  #
  #     while (entry = io.get_next_entry)
  #       puts "Contents of #{entry.name}: '#{io.read}'"
  #     end
  #   end
  #
  # Unless `Zip.validate_entry_sizes` is `false`, reading raises
  # EntrySizeError if an entry holds more data than its declared size. This
  # cannot be checked for entries that do not declare a size.
  #
  # When `Zip.validate_entry_crcs` is `true`, reaching the end of an entry
  # raises EntryCrcError if the computed CRC-32 does not match the declared
  # CRC. Earlier chunks may already have been returned before the end of the
  # entry is reached, and entries read only partially are not checked. This
  # cannot be checked for AE-2 encrypted entries or streamed entries whose
  # local header does not record a CRC.
  #
  # java.util.zip.ZipInputStream is the original inspiration for this
  # class.
  class InputStream
    CHUNK_SIZE = 32_768 # :nodoc:

    include ::Zip::IOExtras::AbstractInputStream

    # Opens the indicated zip file. An exception is thrown
    # if the specified offset in the specified filename is
    # not a local zip entry header.
    #
    # @param context [String||IO||StringIO] file path or IO/StringIO object
    # @param offset [Integer] offset in the IO/StringIO
    # This method also accepts the standard IO encoding options:
    # `external_encoding:`, `internal_encoding:` and `encoding:`.
    def initialize(context, offset: 0, decrypter: nil, **opts)
      super(**opts)
      @archive_io = get_io(context, offset)
      @decompressor = ::Zip::NullDecompressor
      @decrypter = decrypter
      @current_entry = nil
      @complete_entry = nil
      @crc = 0
      @expected_crc = nil
    end

    # Close this InputStream. All further IO will raise an IOError.
    def close
      @archive_io.close
    end

    # Returns an Entry object and positions the stream at the beginning of
    # the entry data. It is necessary to call this method on a newly created
    # InputStream before reading from the first entry in the archive.
    # Returns nil when there are no more entries.
    #
    # Raises InvalidEntryError if the next entry cannot be read, such as one
    # with an unsupported AES encryption strength, a Zip64 extra field that is
    # missing a size, or sizes that are inconsistent with its AES encryption.
    # The stream cannot move past such an entry, so any entries after it cannot
    # be read either.
    def get_next_entry
      unless @current_entry.nil?
        raise StreamingError, @current_entry if @current_entry.incomplete?

        @archive_io.seek(@current_entry.next_header_offset, IO::SEEK_SET)

        # This only describes the entry that we are moving on from.
        @complete_entry = nil
      end

      open_entry
    end

    # Rewinds the stream to the beginning of the current entry.
    def rewind
      return if @current_entry.nil?

      @lineno = 0
      @pos    = 0
      @archive_io.seek(@current_entry.local_header_offset, IO::SEEK_SET)
      open_entry
    end

    # Modelled after IO#sysread.
    #
    # Reads up to maxlen bytes from the stream; returns a string
    # (either a new string or the given out_string).
    # Its encoding is the unchanged encoding of out_string, if out_string is
    # given; ASCII-8BIT, otherwise. Output contains maxlen bytes from the
    # stream, if available; otherwise contains all available bytes, if any
    # available; otherwise is an empty string.
    #
    # This method should not be used with buffered input stream-reader methods,
    # such as #read, #readline, #gets.
    def sysread(maxlen = nil, out_string = nil)
      # Remove the default value for maxlen for version 4.
      return (maxlen.nil? || maxlen.zero? ? '' : nil) if eof?

      output = produce_input(maxlen)

      if out_string.nil?
        output.force_encoding(@internal_encoding || @external_encoding)
      else
        encoding = out_string.encoding
        out_string.replace(output).force_encoding(encoding)
      end
    end

    # Returns the size of the current entry, or `nil` if there isn't one.
    def size
      return if @current_entry.nil?

      @current_entry.size
    end

    class << self
      # Same as #initialize but if a block is passed the opened
      # stream is passed to the block and closed when the block
      # returns.
      def open(filename_or_io, offset: 0, decrypter: nil, **opts)
        zio = new(filename_or_io, offset: offset, decrypter: decrypter, **opts)
        return zio unless block_given?

        begin
          yield zio
        ensure
          zio.close if zio
        end
      end
    end

    protected

    def get_io(io_or_file, offset = 0) # :nodoc:
      if io_or_file.respond_to?(:seek)
        io = io_or_file.dup
        io.seek(offset, ::IO::SEEK_SET)
        io
      else
        file = ::File.open(io_or_file, 'rb')
        file.seek(offset, ::IO::SEEK_SET)
        file
      end
    end

    def open_entry # :nodoc:
      @current_entry = ::Zip::Entry.read_local_entry(@archive_io)
      @crc = 0
      @expected_crc = declared_entry_crc
      return if @current_entry.nil?

      if @current_entry.incomplete? && @current_entry.compressed_size == 0 && !@complete_entry
        raise StreamingError, @current_entry
      end

      @decompressor = assemble_io
      flush
      @bytes_produced = 0
      @current_entry
    end

    def assemble_io # :nodoc:
      io = if @current_entry.encrypted?
             raise Error, 'A password is required to decode this zip file.' if @decrypter.nil?

             @decrypted_io = get_decrypted_io
           else
             @decrypted_io = nil
             @archive_io
           end

      get_decompressor(io)
    end

    def get_decrypted_io # :nodoc:
      header = @archive_io.read(@decrypter.header_bytesize)
      @decrypter.reset!(header)

      compressed_size =
        if @current_entry.incomplete? && @current_entry.crc == 0 &&
           @current_entry.compressed_size == 0 && @complete_entry
          @complete_entry.compressed_size
        else
          @current_entry.compressed_size
        end

      if @decrypter.kind_of?(::Zip::AESDecrypter)
        compressed_size -= @decrypter.header_bytesize
        compressed_size -= ::Zip::AESEncryption::AUTHENTICATION_CODE_LENGTH
        check_aes_sizes(compressed_size)
      end

      ::Zip::DecryptedIo.new(@archive_io, @decrypter, compressed_size)
    end

    def get_decompressor(io) # :nodoc:
      return ::Zip::NullDecompressor if @current_entry.nil?

      decompressor_class = ::Zip::Decompressor.find_by_compression_method(
        @current_entry.compression_method
      )
      if decompressor_class.nil?
        raise ::Zip::CompressionMethodError, @current_entry.compression_method
      end

      decompressor_class.new(io, decompressed_size)
    end

    def decompressed_size # :nodoc:
      if @current_entry.incomplete? && @current_entry.crc == 0 &&
         @current_entry.size == 0 && @complete_entry
        @complete_entry.size
      else
        @current_entry.size
      end
    end

    def produce_input(maxlen = CHUNK_SIZE) # :nodoc:
      output = @decompressor.read(limit_to_entry_size(maxlen))
      check_entry_size(output)
      @crc = ::Zlib.crc32(output, @crc) if output && @expected_crc
      verify_entry_integrity
      output
    end

    def input_finished? # :nodoc:
      verify_entry_integrity
      @decompressor.eof?
    end

    private

    # Never ask for more than one byte beyond the declared size of the entry.
    # That is enough to detect an entry that is larger than it claims to be,
    # without having to hold all of it in memory first.
    def limit_to_entry_size(maxlen)
      limit = entry_size_limit
      return maxlen if limit.nil?

      [maxlen, limit - @bytes_produced + 1].compact.min
    end

    # As in `Entry#extract`, make sure that we never return more data than the
    # entry declares, so that callers can trust `Entry#size`.
    def check_entry_size(output)
      limit = entry_size_limit
      return if output.nil? || limit.nil?

      @bytes_produced += output.bytesize
      return if @bytes_produced <= limit

      error = EntrySizeError.new(@complete_entry || @current_entry)
      raise error
    end

    # The size the caller can see: the central directory's, if we have it.
    # Returns `nil` if there is nothing to check against, which includes
    # streamed entries that do not declare a size in their local header.
    def entry_size_limit
      return unless Zip.validate_entry_sizes
      return @complete_entry.size if @complete_entry
      return if @current_entry.nil?
      return if @current_entry.incomplete? && @current_entry.size.zero?

      @current_entry.size
    end

    # The sizes in the entry headers are not covered by the AES
    # authentication code, so make sure that they are consistent with each
    # other before trusting them.
    def check_aes_sizes(payload_size)
      if payload_size.negative?
        raise InvalidEntryError.new(
          @current_entry.name, 'compressed size is too small for AES encrypted data'
        )
      end
      return unless @current_entry.compression_method == ::Zip::COMPRESSION_METHOD_STORE

      # Stored data is the same size as its encrypted form.
      return if payload_size == decompressed_size

      raise InvalidEntryError.new(
        @current_entry.name, 'stored AES encrypted data does not match its uncompressed size'
      )
    end

    # The decompressor decides when it has reached the end of an entry, based
    # on data that is not covered by any integrity check, so once it has
    # finished, make sure that all of the encrypted data has been consumed
    # and verified.
    def verify_entry_integrity
      # `Inflater#eof?` can read ahead, so only ask if there is something to verify.
      return unless (@decrypted_io || @expected_crc) && @decompressor.eof?

      @decrypted_io&.finish!
      return if @expected_crc.nil? || @crc == @expected_crc

      raise EntryCrcError.new(@complete_entry || @current_entry, @expected_crc, @crc)
    end

    # The CRC the caller can see: the central directory's, if we have it.
    # Returns `nil` if there is nothing to check against. AE-2 entries do not
    # store a CRC; AE-1 entries do.
    def declared_entry_crc
      return if !Zip.validate_entry_crcs || @current_entry.nil?
      return if @current_entry.extra[:aes]&.vendor_version == ::Zip::AESEncryption::VERSION_AE_2
      return @complete_entry.crc if @complete_entry
      return if @current_entry.incomplete? && @current_entry.crc.zero?

      @current_entry.crc
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
