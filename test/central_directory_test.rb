# frozen_string_literal: true

require_relative 'test_helper'

class ZipCentralDirectoryTest < Minitest::Test
  DOS_DATE = 0x21 # 1980-01-01.

  def teardown
    ::Zip.reset!
  end

  def test_read_from_stream
    ::File.open(TestZipFile::TEST_ZIP2.zip_name, 'rb') do |zip_file|
      cdir = ::Zip::CentralDirectory.new
      cdir.read_from_stream(zip_file)

      assert_equal(TestZipFile::TEST_ZIP2.entry_names.size, cdir.size)
      assert_equal(cdir.entries.map(&:name).sort, TestZipFile::TEST_ZIP2.entry_names.sort)
      assert_equal(TestZipFile::TEST_ZIP2.comment, cdir.comment)
    end
  end

  def test_read_from_invalid_stream
    File.open('test/data/file2.txt', 'rb') do |zip_file|
      cdir = ::Zip::CentralDirectory.new
      cdir.read_from_stream(zip_file)
    end
    raise 'ZipError expected!'
  rescue ::Zip::Error
  end

  def test_read_eocd_with_wrong_cdir_offset_from_file
    ::File.open('test/data/testDirectory.bin', 'rb') do |f|
      assert_raises(::Zip::Error) do
        cdir = ::Zip::CentralDirectory.new
        cdir.read_from_stream(f)
      end
    end
  end

  def test_read_eocd_with_wrong_cdir_offset_from_buffer
    ::File.open('test/data/testDirectory.bin', 'rb') do |f|
      assert_raises(::Zip::Error) do
        cdir = ::Zip::CentralDirectory.new
        cdir.read_from_stream(StringIO.new(f.read))
      end
    end
  end

  def test_read_truncated_eocd
    data = ::File.binread('test/data/rubycode.zip') # It has no archive comment.

    # Keep the EOCD signature, but cut off some or all of the rest of the record.
    (1..18).each do |cut|
      io = StringIO.new(data[0...-cut])

      error = assert_raises(::Zip::Error) do
        ::Zip::CentralDirectory.new.read_from_stream(io)
      end
      assert_equal('Zip end of central directory record is truncated', error.message)

      assert_raises(::Zip::Error) do
        ::Zip::CentralDirectory.new.count_entries(io)
      end
    end
  end

  def test_read_zip64_eocd_locator_pointing_elsewhere
    # The archive comment is as long as it can be, so the Zip64 EOCD is not in
    # the data read from the end of the file, and is found from the locator.
    data = ::File.binread('test/data/zip64_max_length_file_comment.zip')
    locator = data.rindex("PK\x06\x07".b)

    [
      locator - 55,       # Too close to the locator for a whole Zip64 EOCD.
      locator + 1,        # After the locator.
      data.bytesize,      # The end of the file.
      0xFFFFFFFFFFFFFFFF, # Further than `seek` can go.
      0                   # Not a Zip64 EOCD.
    ].each do |offset|
      data[locator + 8, 8] = [offset].pack('Q<')

      assert_raises(::Zip::Error) do
        ::Zip::CentralDirectory.new.read_from_stream(StringIO.new(data))
      end
    end
  end

  def test_read_truncated_zip64_eocd
    data = ::File.binread('test/data/zip64-sample.zip')
    locator = data.rindex("PK\x06\x07".b)

    # A Zip64 EOCD signature at the end of the Zip64 EOCD is found first, but
    # there is no room after it for the rest of the record.
    data[locator - 4, 4] = "PK\x06\x06".b

    error = assert_raises(::Zip::Error) do
      ::Zip::CentralDirectory.new.read_from_stream(StringIO.new(data))
    end
    assert_equal('Zip64 end of central directory record is truncated', error.message)
  end

  def test_read_zip64_eocd_with_cdir_offset_too_big_to_seek_to
    data = ::File.binread('test/data/zip64-sample.zip')
    zip64_eocd = data.rindex("PK\x06\x06".b)
    data[zip64_eocd + 48, 8] = [0xFFFFFFFFFFFFFFFF].pack('Q<')

    zip_name = 'test/data/generated/zip64_cdir_offset.zip'
    ::File.binwrite(zip_name, data)
    ::File.open(zip_name, 'rb') do |f|
      assert_raises(::Zip::Error) do
        ::Zip::CentralDirectory.new.read_from_stream(f)
      end
    end

    assert_raises(::Zip::Error) do
      ::Zip::CentralDirectory.new.read_from_stream(StringIO.new(data))
    end
  end

  def test_read_zip64_eocd_with_wrong_record_size
    data = ::File.binread('test/data/zip64-sample.zip')
    zip64_eocd = data.rindex("PK\x06\x06".b)
    data[zip64_eocd + 4, 8] = [0xFFFFFFFFFFFFFFFF].pack('Q<')

    cdir = ::Zip::CentralDirectory.new
    cdir.read_from_stream(StringIO.new(data)) # Should not raise anything.
    assert_equal(2, cdir.size)
  end

  def test_read_file_with_cdir_headers_in_payload
    ::File.open('test/data/zipWithCDirHeadersInPayload.zip', 'rb') do |f|
      cdir = ::Zip::CentralDirectory.new
      cdir.read_from_stream(f) # Should not raise anything.

      entry = cdir.entries.first
      entry.get_input_stream do |is|
        content = is.read
        assert_equal("PK\x06\x06\nPK\x06\x07", content)
      end
    end
  end

  def test_warn_file_with_too_high_number_of_entries_declared
    ::File.open('test/data/zipWithTooBigCDirSizeField.zip', 'rb') do |f|
      cdir = ::Zip::CentralDirectory.new

      assert_output('', /Zip consistency problem:/) do
        cdir.read_from_stream(f) # Should not raise anything, but should warn.
      end
    end

    ::File.open('test/data/zipWithTooBigCDirSizeField64.zip', 'rb') do |f|
      cdir = ::Zip::CentralDirectory.new

      assert_output('', /Zip consistency problem:/) do
        cdir.read_from_stream(f) # Should not raise anything, but should warn.
      end
    end
  end

  def test_error_file_with_too_high_number_of_entries_declared
    Zip.validate_declared_number_of_entries = true

    ::File.open('test/data/zipWithTooBigCDirSizeField.zip', 'rb') do |f|
      cdir = ::Zip::CentralDirectory.new

      assert_raises(::Zip::EntryNumberMismatchError) do
        cdir.read_from_stream(f)
      end
    end

    ::File.open('test/data/zipWithTooBigCDirSizeField64.zip', 'rb') do |f|
      cdir = ::Zip::CentralDirectory.new

      assert_raises(::Zip::EntryNumberMismatchError) do
        cdir.read_from_stream(f)
      end
    end
  end

  def test_count_entries
    [
      ['test/data/osx-archive.zip', 4],
      ['test/data/zip64-sample.zip', 2],
      ['test/data/max_length_file_comment.zip', 1],
      ['test/data/zipWithCDirHeadersInPayload.zip', 1],
      ['test/data/100000-files.zip', 100_000]
    ].each do |filename, num_entries|
      cdir = ::Zip::CentralDirectory.new

      ::File.open(filename, 'rb') do |f|
        assert_equal(num_entries, cdir.count_entries(f))

        f.seek(0)
        s = StringIO.new(f.read)
        assert_equal(num_entries, cdir.count_entries(s))
      end
    end
  end

  def test_write_to_stream
    entries = [
      ::Zip::Entry.new(
        'file.zip', 'flimse',
        comment: 'myComment', extra: 'somethingExtra'
      ),
      ::Zip::Entry.new('file.zip', 'secondEntryName'),
      ::Zip::Entry.new('file.zip', 'lastEntry.txt', comment: 'Has a comment')
    ]

    cdir = ::Zip::CentralDirectory.new(entries, 'my zip comment')
    File.open('test/data/generated/cdirtest.bin', 'wb') do |f|
      cdir.write_to_stream(f)
    end

    cdir_readback = ::Zip::CentralDirectory.new
    File.open('test/data/generated/cdirtest.bin', 'rb') do |f|
      cdir_readback.read_from_stream(f)
    end

    assert_equal(cdir.entries.sort, cdir_readback.entries.sort)
  end

  def test_write_to_stream_with_too_long_archive_comment
    # The archive comment length is a 16-bit field. A longer comment used
    # to be written anyway, producing an archive that could not be read
    # back because its end of central directory record could not be found.
    cdir = ::Zip::CentralDirectory.new([], 'x' * 65_536)

    error = assert_raises(::Zip::Error) do
      cdir.write_to_stream(StringIO.new(''.b))
    end
    assert_match(/Archive comment is too long/, error.message)
  end

  def test_write_to_stream_with_too_long_entry_comment
    # The entry comment length is a 16-bit field. A longer comment used
    # to be written anyway, silently truncating the stored length.
    entries = [::Zip::Entry.new('file.zip', 'entry.txt', comment: 'x' * 65_536)]
    cdir = ::Zip::CentralDirectory.new(entries)

    error = assert_raises(::Zip::Error) do
      cdir.write_to_stream(StringIO.new(''.b))
    end
    assert_match(/Entry comment for 'entry\.txt' is too long/, error.message)
  end

  def test_write_to_stream_with_max_length_comments
    entries = [::Zip::Entry.new('file.zip', 'entry.txt', comment: 'y' * 65_535)]
    cdir = ::Zip::CentralDirectory.new(entries, 'x' * 65_535)
    io = StringIO.new(''.b)
    cdir.write_to_stream(io)

    cdir_readback = ::Zip::CentralDirectory.new
    io.rewind
    cdir_readback.read_from_stream(io)

    assert_equal('x' * 65_535, cdir_readback.comment)
    assert_equal('y' * 65_535, cdir_readback.entries.first.comment)
  end

  def test_write64_to_stream_65536_entries
    skip unless ENV['FULL_ZIP64_TEST']

    entries = []
    0x10000.times do |i|
      entries << Zip::Entry.new('file.zip', "#{i}.txt")
    end

    cdir = Zip::CentralDirectory.new(entries)
    File.open('test/data/generated/cdir64test.bin', 'wb') do |f|
      cdir.write_to_stream(f)
    end

    cdir_readback = Zip::CentralDirectory.new
    File.open('test/data/generated/cdir64test.bin', 'rb') do |f|
      cdir_readback.read_from_stream(f)
    end

    assert_equal(0x10000, cdir_readback.size)

    # Consider reinstating the instance variable below at some point,
    # but for now it's best not to expose it only for testing purposes.
    # assert_equal(Zip::VERSION_NEEDED_TO_EXTRACT_ZIP64, cdir_readback.instance_variable_get(:@version_needed_for_extract))
  end

  def test_equality
    cdir1 = ::Zip::CentralDirectory.new(
      [
        ::Zip::Entry.new('file.zip', 'flimse', extra: 'somethingExtra'),
        ::Zip::Entry.new('file.zip', 'secondEntryName'),
        ::Zip::Entry.new('file.zip', 'lastEntry.txt')
      ],
      'my zip comment'
    )
    cdir2 = ::Zip::CentralDirectory.new(
      [
        ::Zip::Entry.new('file.zip', 'flimse', extra: 'somethingExtra'),
        ::Zip::Entry.new('file.zip', 'secondEntryName'),
        ::Zip::Entry.new('file.zip', 'lastEntry.txt')
      ],
      'my zip comment'
    )
    cdir3 = ::Zip::CentralDirectory.new(
      [
        ::Zip::Entry.new('file.zip', 'flimse', extra: 'somethingExtra'),
        ::Zip::Entry.new('file.zip', 'secondEntryName'),
        ::Zip::Entry.new('file.zip', 'lastEntry.txt')
      ],
      'comment?'
    )
    cdir4 = ::Zip::CentralDirectory.new(
      [
        ::Zip::Entry.new('file.zip', 'flimse', extra: 'somethingExtra'),
        ::Zip::Entry.new('file.zip', 'lastEntry.txt')
      ],
      'comment?'
    )
    assert_equal(cdir1, cdir1)
    assert_equal(cdir1, cdir2)

    assert(cdir1 != cdir3)
    assert(cdir2 != cdir3)
    assert(cdir2 != cdir3)
    assert(cdir3 != cdir4)

    assert(cdir3 != 'hello')
  end

  # A central Zip64 extra field that doesn't hold the relative header offset
  # (because the offset fits in 32 bits) must not stop the local extra field
  # from being read.
  def test_read_local_extra_field_with_zip64_field_without_offset
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      [['a.txt', 1_000, 1_001], ['b.txt', 2_000, 2_001]].each do |name, uid, gid|
        extra = ['Ux', 4, uid, gid].pack('a2vvv')
        zos.put_next_entry(::Zip::Entry.new('test.zip', name, extra: extra))
        zos << 'hello'
      end
    end

    ::Zip::File.open_buffer(buffer) do |zip_file|
      [['a.txt', 1_000, 1_001], ['b.txt', 2_000, 2_001]].each do |name, uid, gid|
        entry = zip_file.get_entry(name)

        assert_predicate(entry, :zip64?)
        assert_nil(entry.extra[:zip64].relative_header_offset)
        assert_equal(uid, entry.extra[:iunix].uid)
        assert_equal(gid, entry.extra[:iunix].gid)
      end
    end
  end

  def test_read_entries_sharing_a_large_local_header_raises
    data = archive_with_shared_local_header(64, unknown_extra_field(65_531))

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  def test_read_entries_sharing_an_empty_local_header
    data = archive_with_shared_local_header(64, ''.b)
    zip_file = ::Zip::File.open_buffer(::StringIO.new(data))

    assert_equal 64, zip_file.entries.size
  end

  def test_read_entries_sharing_a_small_local_header
    data = archive_with_shared_local_header(2, unknown_extra_field(16))
    zip_file = ::Zip::File.open_buffer(::StringIO.new(data))

    assert_equal 2, zip_file.entries.size
  end

  def test_read_entries_with_overlapping_local_headers_raises
    # Local headers nested inside a single region, each of which has an
    # extra field that runs to the end of that region.
    region = "\0".b * 65_000
    offsets = (0...(region.bytesize - 2048)).step(64).map do |offset|
      extra_length = region.bytesize - offset - 31
      region[offset, 31] = local_header(extra_length)
      offset
    end

    central = offsets.each_with_index.map { |offset, i| central_header(format('%05d', i), offset) }.join
    data = region + central + eocd(offsets.size, central.bytesize, region.bytesize)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  private

  def unknown_extra_field(length)
    "\x77\x77".b + [length].pack('v') + ("\0".b * length)
  end

  # A local header for a one-byte name, 'a', with no data.
  def local_header(extra_length)
    "PK\x03\x04".b +
      [20, 0, 0, 0, DOS_DATE, 0, 0, 0, 1, extra_length].pack('vvvvvVVVvv') + 'a'.b
  end

  def central_header(name, offset)
    "PK\x01\x02".b +
      [20, 20, 0, 0, 0, DOS_DATE, 0, 0, 0, name.bytesize, 0, 0, 0, 0, 0, offset].pack('vvvvvvVVVvvvvvVV') + name
  end

  def eocd(count, size, offset)
    "PK\x05\x06".b + [0, 0, count, count, size, offset, 0].pack('vvvvVVv')
  end

  def archive_with_shared_local_header(count, extra)
    local = local_header(extra.bytesize) + extra
    central = (0...count).map { |i| central_header(format('%05d', i), 0) }.join
    local + central + eocd(count, central.bytesize, local.bytesize)
  end
end
