# frozen_string_literal: true

require 'stringio'

require_relative 'test_helper'
require_relative 'helpers/assert_entry'
require_relative 'helpers/crafted_archives'

class ZipInputStreamTest < Minitest::Test
  include AssertEntry
  include CraftedArchives

  DOS_DATE = 0x21 # 1980-01-01.

  class IOLike
    extend Forwardable

    def initialize(path, mode)
      @file = File.new(path, mode)
    end

    delegate [:tell, :seek, :read, :eof?, :close] => :@file
  end

  def test_new
    zis = ::Zip::InputStream.new(TestZipFile::TEST_ZIP2.zip_name)
    assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
    assert_equal(true, zis.eof?)
    zis.close
  end

  def test_open_with_block
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
      assert_equal(true, zis.eof?)
    end
  end

  def test_open_without_block
    zis = ::Zip::InputStream.open(File.new(TestZipFile::TEST_ZIP2.zip_name, 'rb'))
    assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
  end

  def test_open_buffer_with_block
    ::Zip::InputStream.open(File.new(TestZipFile::TEST_ZIP2.zip_name, 'rb')) do |zis|
      assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
      assert_equal(true, zis.eof?)
    end
  end

  def test_open_string_io_without_block
    string_io = ::StringIO.new(::File.read(TestZipFile::TEST_ZIP2.zip_name, mode: 'rb'))
    zis = ::Zip::InputStream.open(string_io)
    assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
  end

  def test_open_string_io_with_block
    string_io = ::StringIO.new(::File.read(TestZipFile::TEST_ZIP2.zip_name, mode: 'rb'))
    ::Zip::InputStream.open(string_io) do |zis|
      assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
      assert_equal(true, zis.eof?)
    end
  end

  def test_open_buffer_without_block
    zis = ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name)
    assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
  end

  def test_open_io_like_with_block
    ::Zip::InputStream.open(IOLike.new(TestZipFile::TEST_ZIP2.zip_name, 'rb')) do |zis|
      assert_stream_contents(zis, TestZipFile::TEST_ZIP2)
      assert_equal(true, zis.eof?)
    end
  end

  def test_open_file_with_gp3bit_set
    ::Zip::InputStream.open('test/data/gpbit3stored.zip') do |zis|
      error = assert_raises(::Zip::StreamingError) do
        zis.get_next_entry
      end
      assert_match(/file1\.txt/, error.message)
      assert_equal('file1.txt', error.entry.name)
    end
  end

  def test_open_file_with_gp3bit_set_created_by_osx_archive
    ::Zip::InputStream.open('test/data/osx-archive.zip') do |zis|
      error = assert_raises(::Zip::StreamingError) do
        zis.get_next_entry
      end
      assert_match(/1\.txt/, error.message)
      assert_equal('1.txt', error.entry.name)
    end
  end

  def test_open_split_archive_raises_error
    ::Zip::InputStream.open('test/data/invalid-split.zip') do |zis|
      error = assert_raises(::Zip::SplitArchiveError) do
        zis.get_next_entry
      end
      refute(error.message.empty?)
    end
  end

  def test_open_encrypted_archive_raises_error
    ::Zip::InputStream.open('test/data/zipWithEncryption.zip') do |zis|
      assert_raises(::Zip::Error) do
        zis.get_next_entry
      end
    end
  end

  def test_size_no_entry
    zis = ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name)
    assert_nil(zis.size)
  end

  def test_size_with_entry
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      assert_equal(123_702, zis.size)
    end
  end

  def test_get_entry_ftypes
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP4.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal(:file, entry.ftype)

      entry = zis.get_next_entry
      assert_equal(:directory, entry.ftype)
    end
  end

  def test_incomplete_reads
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      entry = zis.get_next_entry # longAscii.txt
      assert_equal(false, zis.eof?)
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[0], entry.name)
      assert !zis.gets.empty?
      assert_equal(false, zis.eof?)
      entry = zis.get_next_entry # empty.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[1], entry.name)
      assert_equal(0, entry.size)
      assert_nil(zis.gets)
      assert_equal(true, zis.eof?)
      entry = zis.get_next_entry # empty_chmod640.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[2], entry.name)
      assert_equal(0, entry.size)
      assert_nil(zis.gets)
      assert_equal(true, zis.eof?)
      entry = zis.get_next_entry # short.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[3], entry.name)
      assert !zis.gets.empty?
      entry = zis.get_next_entry # longBinary.bin
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[4], entry.name)
      assert !zis.gets.empty?
    end
  end

  def test_incomplete_reads_from_string_io
    string_io = ::StringIO.new(::File.read(TestZipFile::TEST_ZIP2.zip_name, mode: 'rb'))
    ::Zip::InputStream.open(string_io) do |zis|
      entry = zis.get_next_entry # longAscii.txt
      assert_equal(false, zis.eof?)
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[0], entry.name)
      assert !zis.gets.empty?
      assert_equal(false, zis.eof?)
      entry = zis.get_next_entry # empty.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[1], entry.name)
      assert_equal(0, entry.size)
      assert_nil(zis.gets)
      assert_equal(true, zis.eof?)
      entry = zis.get_next_entry # empty_chmod640.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[2], entry.name)
      assert_equal(0, entry.size)
      assert_nil(zis.gets)
      assert_equal(true, zis.eof?)
      entry = zis.get_next_entry # short.txt
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[3], entry.name)
      assert !zis.gets.empty?
      entry = zis.get_next_entry # longBinary.bin
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[4], entry.name)
      assert !zis.gets.empty?
    end
  end

  def test_read_with_number_of_bytes_returns_nil_at_eof
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      entry = zis.get_next_entry # longAscii.txt
      zis.read(entry.size)
      assert_equal(true, zis.eof?)
      assert_nil(zis.read(1))
      assert_nil(zis.read(1))
    end
  end

  def test_read_with_zero_returns_empty_string
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      assert_equal('', zis.read(0))
    end
  end

  def test_rewind
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      e = zis.get_next_entry
      assert_equal(TestZipFile::TEST_ZIP2.entry_names[0], e.name)

      # Do a little reading
      buf = +''
      buf << zis.read(100)
      assert_equal(100, zis.pos)
      buf << (zis.gets || '')
      buf << (zis.gets || '')
      assert_equal(false, zis.eof?)

      zis.rewind

      buf2 = +''
      buf2 << zis.read(100)
      buf2 << (zis.gets || '')
      buf2 << (zis.gets || '')

      assert_equal(buf, buf2)

      zis.rewind
      assert_equal(false, zis.eof?)
      assert_equal(0, zis.pos)

      assert_entry(e.name, zis, e.name)
    end
  end

  def test_mix_read_and_gets
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      assert_equal('#!/usr/bin/env ruby', zis.gets(chomp: true))
      assert_equal(false, zis.eof?)
      assert_equal('', zis.gets(chomp: true))
      assert_equal(false, zis.eof?)
      assert_equal('$VERBOSE =', zis.read(10))
      assert_equal(false, zis.eof?)
    end
  end

  def test_ungetc
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      first_line = zis.gets(chomp: true)
      first_line.reverse.bytes.each { |b| zis.ungetc(b) }
      assert_equal('#!/usr/bin/env ruby', zis.gets(chomp: true))
      assert_equal('$VERBOSE =', zis.read(10))
    end
  end

  def test_ungetc_moves_pos_back
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      first_char = zis.read(1)
      zis.ungetc(first_char)
      assert_equal(0, zis.pos)
      assert_equal(first_char, zis.read(1))
      assert_equal(1, zis.pos)

      # As with StringIO, pos never goes below zero.
      zis.ungetc(first_char)
      zis.ungetc('a')
      assert_equal(0, zis.pos)
    end
  end

  def test_ungetc_string_matches_string_io
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      entry = zis.get_next_entry
      io = StringIO.new(zis.read)
      zis.rewind

      assert_equal(io.tap(&:rewind).read(5), zis.read(5))

      # Longer than what has been read and multibyte strings.
      ['XXXXXXXXXX', 'é'].each do |data|
        io.ungetc(data)
        zis.ungetc(data)
        assert_equal(io.pos, zis.pos)
      end

      # TruffleRuby's StringIO raises on nil; Zip::InputStream ignores it.
      zis.ungetc(nil)
      assert_equal(io.pos, zis.pos)

      rest = zis.read
      assert_equal(io.read.b, rest.b)
      assert_operator(rest.bytesize, :>, entry.size)
    end
  end

  def test_ungetc_multibyte_integer_matches_utf8_string_io
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      zis.read(1)
      io = StringIO.new('abc')
      io.read(1)

      io.ungetc(0x20AC)
      zis.ungetc(0x20AC)
      assert_equal(io.pos, zis.pos)
      assert_equal(io.read(3).b, zis.read(3).b)
      assert_equal(io.pos, zis.pos)

      # A byte-sized integer still pushes back one byte on a binary stream.
      zis.ungetc(0xE9)
      assert_equal("\\xE9".b, zis.read(1).b)
    end
  end

  def test_readline_then_read
    ::Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry
      assert_equal("#!/usr/bin/env ruby\n", zis.readline)
      refute(zis.eof?)
      refute_empty(zis.read) # Also should not raise an error.
      assert(zis.eof?)
    end
  end

  def test_eof_empty_deflated_entry
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('empty.txt')
    end

    ::Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal(::Zip::COMPRESSION_METHOD_DEFLATE, entry.compression_method)
      assert(zis.eof?)
      assert_raises(EOFError) { zis.readline }
      assert_nil(zis.gets(nil))
    end
  end

  # Remove the default value for InputStream#sysread(maxlen) for version 4
  # and remove this test.
  def test_sysread_with_no_maxlen_deflated
    Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry

      # Read with no maxlen specified. Should read the entire entry.
      buffer = zis.sysread
      assert_equal(123_702, buffer.length)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      # Now at EOF, should return empty string.
      assert_empty(zis.sysread)
    end
  end

  # Remove the default value for InputStream#sysread(maxlen) for version 4
  # and remove this test.
  def test_sysread_with_no_maxlen_stored
    Zip::InputStream.open('test/data/zipWithStoredCompression.zip') do |zis|
      zis.get_next_entry

      # Read with no maxlen specified. Should read the entire entry.
      buffer = zis.sysread
      assert_equal(1327, buffer.length)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      # Now at EOF, should return empty string.
      assert_empty(zis.sysread)
    end
  end

  def test_sysread_text_deflated
    Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name) do |zis|
      zis.get_next_entry

      # Read with no buffer specified.
      # No buffer means the returned string should be ASCII-8BIT encoded.
      buffer = zis.sysread(20)
      assert_equal("#!/usr/bin/env ruby\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      # Read with a buffer specified.
      # The buffer's encoding should be preserved and the read data should be forced to that encoding.
      buffer = +''
      output = zis.sysread(17, buffer)
      assert_equal("\n$VERBOSE = true\n", buffer)
      assert_same(buffer, output)
      assert_equal(Encoding::UTF_8, buffer.encoding)

      # Read with an ASCII-8BIT encoded buffer specified.
      buffer = +''.b
      zis.sysread(20, buffer)
      assert_equal("\nrequire 'rubyunit'\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)
    end
  end

  def test_sysread_text_stored
    Zip::InputStream.open('test/data/zipWithStoredCompression.zip') do |zis|
      zis.get_next_entry

      buffer = zis.sysread(24)
      assert_equal("\nAUTOMAKE_OPTIONS = gnu\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      buffer = +''
      zis.sysread(23, buffer)
      assert_equal("\nEXTRA_DIST = test.zip\n", buffer)
      assert_equal(Encoding::UTF_8, buffer.encoding)

      buffer = +''.b
      zis.sysread(14, buffer)
      assert_equal("\nCXXFLAGS= -g\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)
    end
  end

  def test_sysread_text_stored_encrypted
    Zip::InputStream.open(
      'test/data/zipWithStoredCompressionAndEncryption.zip',
      decrypter: Zip::TraditionalDecrypter.new('password')
    ) do |zis|
      zis.get_next_entry

      buffer = zis.sysread(24)
      assert_equal("\nAUTOMAKE_OPTIONS = gnu\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      buffer = +''
      zis.sysread(23, buffer)
      assert_equal("\nEXTRA_DIST = test.zip\n", buffer)
      assert_equal(Encoding::UTF_8, buffer.encoding)

      buffer = +''.b
      zis.sysread(14, buffer)
      assert_equal("\nCXXFLAGS= -g\n", buffer)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)
    end
  end

  def test_sysread_binary_stored
    Zip::InputStream.open('test/data/bin_stored.zip') do |zis|
      zis.get_next_entry

      buffer = zis.sysread(8)
      assert_equal([255, 254, 253, 252, 255, 254, 253, 252], buffer.bytes)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)

      buffer = +''
      zis.sysread(8, buffer)
      assert_equal([255, 254, 253, 252, 255, 254, 253, 252], buffer.bytes)
      assert_equal(Encoding::UTF_8, buffer.encoding)

      buffer = +''.b
      zis.sysread(8, buffer)
      assert_equal([255, 254, 253, 252, 255, 254, 253, 252], buffer.bytes)
      assert_equal(Encoding::ASCII_8BIT, buffer.encoding)
    end
  end

  def test_set_encoding
    Zip::InputStream.open(TestZipFile::TEST_ZIP2.zip_name, internal_encoding: Encoding::UTF_8) do |zis|
      zis.set_encoding(Encoding::UTF_8, Encoding::BINARY)
      zis.get_next_entry
      assert_equal(Encoding::BINARY, zis.readline.encoding)
    end
  end

  # Two empty extended timestamp records are written back as one, so the
  # extra field is shorter once parsed than it is in the archive.
  def test_get_next_entry_after_a_non_canonical_extra_field
    extra = ['UT', 1, 0].pack('a2vC') * 2
    data = [
      local_header('a', extra.bytesize, 'hello'), extra, 'hello'.b,
      local_header('b', 0, 'world'), 'world'.b
    ].join

    ::Zip::InputStream.open(::StringIO.new(data)) do |zis|
      assert_equal('a', zis.get_next_entry.name)
      assert_equal('hello', zis.read)
      assert_equal('b', zis.get_next_entry.name)
      assert_equal('world', zis.read)
      assert_nil(zis.get_next_entry)
    end
  end

  # Local headers nested inside the extra field of the first one, each of
  # which has an extra field that runs to the end of the same block. Each
  # extra field is written back as a single 5 byte UT record, which is
  # exactly the distance from one header to the next.
  def test_get_next_entry_does_not_read_local_headers_inside_an_extra_field
    count = 20
    unit = 39 # A 30 byte header, a 4 byte name and a 5 byte UT record.
    tail = ['UT', 1, 0].pack('a2vC') * 4
    tail_start = count * unit
    block_end = tail_start + tail.bytesize

    data = ''.b
    count.times do |k|
      extra_start = (k * unit) + 34
      data << local_header(format('%04d', k), block_end - extra_start)
      data << ['UT', tail_start - extra_start - 4, 0].pack('a2vC')
    end
    data << tail

    names = []
    ::Zip::InputStream.open(::StringIO.new(data)) do |zis|
      while (entry = zis.get_next_entry)
        names << entry.name
      end
    end

    assert_equal(['0000'], names)
  end

  def test_read_does_not_inflate_past_the_compressed_size
    data = deflated_chain(5, 'A'.b * 10_000)

    ::Zip::InputStream.open(::StringIO.new(data)) do |zis|
      zis.get_next_entry

      assert_raises(::Zip::DecompressionError) { zis.read }
    end
  end

  def test_read_does_not_read_stored_data_past_the_compressed_size
    data = stored_chain(5, 'A'.b * 10_000)

    ::Zip::InputStream.open(::StringIO.new(data)) do |zis|
      zis.get_next_entry

      assert_raises(::Zip::Error) { zis.read }
    end
  end

  def test_read_stored_and_deflated_entries_to_the_end_of_their_data
    stored = 'stored data'.b * 100
    deflated = 'deflated data'.b * 100
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('stored', '', nil, ::Zip::Entry::STORED)
      zos << stored
      zos.put_next_entry('deflated')
      zos << deflated
    end

    ::Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal(stored, zis.read)
      assert_equal(entry.next_header_offset, buffer.tell)

      entry = zis.get_next_entry
      assert_equal(deflated, zis.read)
      assert_equal(entry.next_header_offset, buffer.tell)
    end
  end

  private

  # A local header for a stored entry, without its extra field or data.
  def local_header(name, extra_length, data = ''.b)
    "PK\x03\x04".b +
      [20, 0, 0, 0, DOS_DATE, Zlib.crc32(data), data.bytesize, data.bytesize, name.bytesize, extra_length].pack('vvvvvVVVvv') +
      name.b
  end
end
