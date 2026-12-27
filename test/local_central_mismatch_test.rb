# frozen_string_literal: true

require 'tmpdir'
require_relative 'test_helper'

# Entries whose local and central headers do not describe the same data, and
# entries whose data does not match its CRC-32. Zip::File trusts the central
# directory, and must not return data that disagrees with it.
class LocalCentralMismatchTest < Minitest::Test
  DOS_DATE = 0x21 # 1980-01-01.
  NAME = 'payload.txt'

  def teardown
    ::Zip.reset!
  end

  def test_read_entry_with_different_compression_methods_raises
    data = raw_deflate('INFLATED_FROM_LFH')
    zip = single_entry_zip(
      data,
      local:   header_fields(::Zip::Entry::DEFLATED, 'INFLATED_FROM_LFH', data),
      central: header_fields(::Zip::Entry::STORED, data, data)
    )

    ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
      error = assert_raises(::Zip::InvalidEntryError) { zip_file.read(NAME) }
      assert_equal(NAME, error.entry_name)
    end
  end

  def test_extract_entry_with_different_compression_methods_leaves_no_file
    data = raw_deflate('INFLATED_FROM_LFH')
    zip = single_entry_zip(
      data,
      local:   header_fields(::Zip::Entry::DEFLATED, 'INFLATED_FROM_LFH', data),
      central: header_fields(::Zip::Entry::STORED, data, data)
    )

    assert_extract_raises_and_leaves_no_file(zip, ::Zip::InvalidEntryError)
  end

  # The central directory says that the entry is empty, so it is, whatever
  # the local header says.
  def test_extract_stored_entry_larger_than_its_central_size_uses_the_central_size
    zip = single_entry_zip(
      'LOL',
      local:   header_fields(::Zip::Entry::STORED, 'LOL', 'LOL'),
      central: header_fields(::Zip::Entry::STORED, '', '')
    )

    Dir.mktmpdir do |dir|
      ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
        assert_equal('', zip_file.read(NAME))
        zip_file.extract(NAME, destination_directory: dir)
      end

      assert_equal('', ::File.read(::File.join(dir, NAME)))
    end
  end

  def test_extract_deflated_entry_longer_than_its_central_size_leaves_no_file
    deflater = ::Zlib::Deflate.new(::Zlib::DEFAULT_COMPRESSION, -::Zlib::MAX_WBITS)
    first = deflater.deflate("BENIGN_TEXT\n", ::Zlib::SYNC_FLUSH)
    data = first + deflater.deflate('EXTRA_LFH_BYTES', ::Zlib::FINISH)
    zip = single_entry_zip(
      data,
      local:   header_fields(::Zip::Entry::DEFLATED, "BENIGN_TEXT\nEXTRA_LFH_BYTES", data),
      central: header_fields(::Zip::Entry::DEFLATED, "BENIGN_TEXT\n", first)
    )

    assert_extract_raises_and_leaves_no_file(zip, ::Zip::Error)
  end

  def test_read_stored_entry_uses_the_central_size
    zip = single_entry_zip(
      'LOLPADDING',
      local:   header_fields(::Zip::Entry::STORED, 'LOL', 'LOLPADDING'),
      central: header_fields(::Zip::Entry::STORED, 'LOLPADDING', 'LOLPADDING')
    )

    ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
      assert_equal('LOLPADDING', zip_file.read(NAME))
    end
  end

  def test_read_entry_with_a_bad_crc_raises
    zip = bad_crc_zip

    ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
      error = assert_raises(::Zip::EntryCRCError) { zip_file.read(NAME) }
      assert_equal(NAME, error.entry.name)
      assert_equal(::Zlib.crc32('GOOD'), error.expected_crc)
      assert_equal(::Zlib.crc32('EVIL'), error.actual_crc)
      assert_equal(
        format(
          "Entry '#{NAME}' has a CRC-32 that does not match its data: expected 0x%08x, got 0x%08x.",
          ::Zlib.crc32('GOOD'), ::Zlib.crc32('EVIL')
        ),
        error.message
      )
    end
  end

  def test_stream_entry_with_a_bad_crc_raises
    ::Zip::InputStream.open(::StringIO.new(bad_crc_zip)) do |zis|
      zis.get_next_entry

      assert_raises(::Zip::EntryCRCError) { zis.read }
    end
  end

  # A caller that rescues the error and reads on must not be told that the
  # entry has simply ended, but it can still move on to the next entry.
  def test_stream_entry_with_a_bad_crc_keeps_raising
    data = local_entry('bad.txt', 'EVIL', crc: ::Zlib.crc32('GOOD')) +
           local_entry('good.txt', 'GOOD', crc: ::Zlib.crc32('GOOD'))

    ::Zip::InputStream.open(::StringIO.new(data)) do |zis|
      zis.get_next_entry
      assert_raises(::Zip::EntryCRCError) { zis.read }

      assert_raises(::Zip::EntryCRCError) { zis.read }
      assert_raises(::Zip::EntryCRCError) { zis.sysread(1) }
      assert_raises(::Zip::EntryCRCError) { zis.eof? }

      assert_equal('good.txt', zis.get_next_entry.name)
      assert_equal('GOOD', zis.read)
    end
  end

  # An entry with a data descriptor whose local header still records a
  # CRC-32 is checked against it.
  def test_stream_entry_with_a_data_descriptor_and_a_bad_crc_raises
    data = raw_deflate('EVIL')
    entry = local_entry(
      NAME, data, method: ::Zip::Entry::DEFLATED, crc: ::Zlib.crc32('GOOD'), size: 0, flags: 8
    )

    ::Zip::InputStream.open(::StringIO.new(entry)) do |zis|
      zis.get_next_entry

      assert_raises(::Zip::EntryCRCError) { zis.read }
    end
  end

  def test_stream_entry_with_a_data_descriptor_and_a_good_crc
    data = raw_deflate('GOOD')
    entry = local_entry(
      NAME, data, method: ::Zip::Entry::DEFLATED, crc: ::Zlib.crc32('GOOD'), size: 0, flags: 8
    )

    ::Zip::InputStream.open(::StringIO.new(entry)) do |zis|
      zis.get_next_entry

      assert_equal('GOOD', zis.read)
    end
  end

  def test_extract_entry_with_a_bad_crc_leaves_no_file
    assert_extract_raises_and_leaves_no_file(bad_crc_zip, ::Zip::EntryCRCError)
  end

  def test_read_empty_entry
    zip = single_entry_zip(
      '',
      local:   header_fields(::Zip::Entry::STORED, '', ''),
      central: header_fields(::Zip::Entry::STORED, '', '')
    )

    ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
      assert_equal('', zip_file.read(NAME))
    end
  end

  def test_sysread_deflated_entry_in_small_chunks
    content = (0...20_000).map { |i| (i * 7 % 251).chr }.join.b
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry(NAME)
      zos << content
    end

    read = +''.b
    ::Zip::InputStream.open(buffer) do |zis|
      zis.get_next_entry
      while (chunk = zis.sysread(7))
        read << chunk
      end
    end

    assert_equal(content, read)
  end

  def test_extract_good_entry_over_an_existing_file
    zip = single_entry_zip(
      'GOOD',
      local:   header_fields(::Zip::Entry::STORED, 'GOOD', 'GOOD'),
      central: header_fields(::Zip::Entry::STORED, 'GOOD', 'GOOD')
    )

    Dir.mktmpdir do |dir|
      path = ::File.join(dir, NAME)
      ::File.write(path, 'OLD')

      ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
        zip_file.extract(NAME, destination_directory: dir) { true }
      end

      assert_equal('GOOD', ::File.read(path))
    end
  end

  private

  def assert_extract_raises_and_leaves_no_file(zip, error_class)
    Dir.mktmpdir do |dir|
      ::Zip::File.open_buffer(::StringIO.new(zip)) do |zip_file|
        assert_raises(error_class) { zip_file.extract(NAME, destination_directory: dir) }
      end

      refute_path_exists(::File.join(dir, NAME))
    end
  end

  def bad_crc_zip
    single_entry_zip(
      'EVIL',
      local:   header_fields(::Zip::Entry::STORED, 'GOOD', 'EVIL'),
      central: header_fields(::Zip::Entry::STORED, 'GOOD', 'EVIL')
    )
  end

  # A local header followed by its data, for reading as a stream.
  def local_entry(name, data, crc:, method: ::Zip::Entry::STORED, size: data.bytesize, flags: 0)
    "PK\x03\x04".b +
      [20, flags, method, 0, DOS_DATE, crc, data.bytesize, size, name.bytesize, 0].pack('vvvvvVVVvv') +
      name.b + data.b
  end

  def raw_deflate(data)
    ::Zlib::Deflate.new(::Zlib::DEFAULT_COMPRESSION, -::Zlib::MAX_WBITS).deflate(data, ::Zlib::FINISH)
  end

  # The fields of one header: its compression method, the CRC-32 and size of
  # `content`, and the compressed size of `stored`.
  def header_fields(method, content, stored)
    { method: method, crc: ::Zlib.crc32(content), size: content.bytesize, compressed_size: stored.bytesize }
  end

  def single_entry_zip(data, local:, central:)
    local_header = "PK\x03\x04".b +
                   [20, 0, local[:method], 0, DOS_DATE, local[:crc], local[:compressed_size], local[:size],
                    NAME.bytesize, 0].pack('vvvvvVVVvv') + NAME.b
    central_header = "PK\x01\x02".b +
                     [20, 20, 0, central[:method], 0, DOS_DATE, central[:crc], central[:compressed_size],
                      central[:size], NAME.bytesize, 0, 0, 0, 0, 0, 0].pack('vvvvvvVVVvvvvvVV') + NAME.b
    body = local_header + data.b
    body + central_header +
      "PK\x05\x06".b + [0, 0, 1, 1, central_header.bytesize, body.bytesize, 0].pack('vvvvVVv')
  end
end
