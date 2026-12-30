# frozen_string_literal: true

require 'tmpdir'

require_relative 'test_helper'
require_relative 'helpers/crafted_archives'

class ZipCentralDirectoryTest < Minitest::Test
  include CraftedArchives

  DOS_DATE = 0x21 # 1980-01-01.

  # A data descriptor, at offset 1, in front of a local header at offset 17.
  DATA_DESCRIPTOR_PREFIX = "\0".b + "PK\x07\x08".b + ("\0".b * 12)

  # Enough padding to put a Zip64 EOCD out of the data read from the end of
  # the file.
  FAR_PADDING = 256 * 1024

  # Records the most data that any one read returns.
  class ReadRecordingIO < StringIO
    attr_reader :largest_read

    def read(...)
      data = super
      @largest_read = [@largest_read.to_i, data.to_s.bytesize].max
      data
    end
  end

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

  # The Zip64 EOCD that the locator points at is too far back to be in the
  # data read from the end of the file, so it has to be read on its own.
  def test_read_zip64_eocd_far_from_its_locator
    io = ReadRecordingIO.new(zip64_end_records(zip64_eocd_record, 0))
    cdir = ::Zip::CentralDirectory.new
    cdir.read_from_stream(io)

    assert_equal(0, cdir.size)
    assert_operator(io.largest_read, :<=, ::Zip::CentralDirectory::MAX_END_OF_CD_SIZE)
  end

  def test_read_zip64_eocd_far_from_its_locator_with_huge_record_size
    io = ReadRecordingIO.new(zip64_end_records(zip64_eocd_record(0xFFFFFFFFFFFFFFFF), 0))
    cdir = ::Zip::CentralDirectory.new
    cdir.read_from_stream(io)

    assert_equal(0, cdir.size)
    assert_operator(io.largest_read, :<=, ::Zip::CentralDirectory::MAX_END_OF_CD_SIZE)
  end

  def test_read_zip64_locator_pointing_far_back_at_no_zip64_eocd
    data = zip64_end_records(''.b, 0)

    [:read_from_stream, :count_entries].each do |method|
      io = ReadRecordingIO.new(data)
      error = assert_raises(::Zip::Error) do
        ::Zip::CentralDirectory.new.send(method, io)
      end

      assert_equal('Zip64 end of central directory signature not found', error.message)
      assert_operator(io.largest_read, :<=, ::Zip::CentralDirectory::MAX_END_OF_CD_SIZE)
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

  def test_read_entries_sharing_an_empty_local_header_raises
    data = archive_with_shared_local_header(64, ''.b)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  def test_read_entries_sharing_a_small_local_header_raises
    data = archive_with_shared_local_header(2, unknown_extra_field(16))

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  # Entries that point at the same local entry would have its data inflated
  # once for each of them, even though each declares an honest size.
  def test_read_entries_sharing_local_data_raises
    payload = 'A'.b * 1_000
    local = local_header(0, payload) + payload
    central = (0...10).map { |i| central_header(format('%05d', i), 0, payload) }.join
    data = local + central + eocd(10, central.bytesize, local.bytesize)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  def test_read_entries_with_a_local_header_inside_local_data_raises
    inner_payload = 'B'.b * 10
    inner = local_header(0, inner_payload) + inner_payload
    outer_payload = ('A'.b * 20) + inner + ('A'.b * 20)
    outer = local_header(0, outer_payload) + outer_payload

    central = central_header('one', 0, outer_payload) +
              central_header('two', local_header(0).bytesize + 20, inner_payload)
    data = outer + central + eocd(2, central.bytesize, outer.bytesize)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  # A data descriptor in front of a local header is skipped when an entry is
  # read, so the header behind it must be checked when the archive is opened.
  def test_read_entries_sharing_a_large_local_header_behind_a_data_descriptor_raises
    data = archive_with_shared_local_header(64, unknown_extra_field(65_531), prefix: true)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  def test_read_entries_sharing_a_small_local_header_behind_a_data_descriptor_raises
    data = archive_with_shared_local_header(2, unknown_extra_field(16), prefix: true)

    assert_raises(::Zip::Error) { ::Zip::File.open_buffer(::StringIO.new(data)) }
  end

  def test_read_entry_behind_a_data_descriptor
    payload = 'hello'.b
    extra = ['Ux', 4, 1_000, 1_001].pack('a2vvv')
    local = DATA_DESCRIPTOR_PREFIX + local_header(extra.bytesize, payload) + extra + payload
    central = central_header('a', 1, payload)
    data = local + central + eocd(1, central.bytesize, local.bytesize)

    ::Zip::File.open_buffer(::StringIO.new(data)) do |zip_file|
      entry = zip_file.get_entry('a')

      assert_equal(1_000, entry.extra[:iunix].uid)
      assert_equal(1_001, entry.extra[:iunix].gid)
      assert_equal(payload, entry.get_input_stream.read)
    end
  end

  # Entries whose declared compressed sizes keep them apart, so that they
  # pass the check when the archive is opened, must not then read on into
  # the entries after them.
  def test_read_deflated_entry_past_its_compressed_size_raises
    data = deflated_chain(5, 'A'.b * 10_000)

    ::Zip::File.open_buffer(::StringIO.new(data)) do |zip_file|
      assert_raises(::Zip::DecompressionError) { zip_file.read('0000') }
    end
  end

  def test_read_stored_entry_past_its_compressed_size_raises
    data = stored_chain(5, 'A'.b * 10_000)

    ::Zip::File.open_buffer(::StringIO.new(data)) do |zip_file|
      assert_raises(::Zip::Error) { zip_file.read('0000') }
    end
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

  # Entries with no local header are not checked for overlaps when an archive
  # is opened, so their data must not be copied when it is saved. Otherwise the
  # same data could be written once for each entry that points at it.
  def test_save_buffer_with_entries_without_local_headers_raises
    zip_file = ::Zip::File.open_buffer(::StringIO.new(archive_without_local_headers(10)))
    assert_equal(10, zip_file.size)

    zip_file.comment = 'changed'
    error = assert_raises(::Zip::InvalidEntryError) { zip_file.write_buffer }
    assert_equal('00000', error.entry_name)
    assert_equal("Entry '00000' cannot be read: no valid local header found.", error.message)
  end

  def test_save_buffer_over_its_source_without_local_headers_raises
    data = archive_without_local_headers(10)
    source = ::StringIO.new(data.dup)

    assert_raises(::Zip::InvalidEntryError) do
      ::Zip::File.open_buffer(source) { |zip_file| zip_file.comment = 'changed' }
    end

    assert_equal(data, source.string)
  end

  def test_commit_with_entries_without_local_headers_raises
    data = archive_without_local_headers(10)

    Dir.mktmpdir do |dir|
      path = ::File.join(dir, 'test.zip')
      ::File.binwrite(path, data)

      assert_raises(::Zip::InvalidEntryError) do
        ::Zip::File.open(path) { |zip_file| zip_file.comment = 'changed' }
      end

      assert_equal(data, ::File.binread(path))
      assert_equal(['test.zip'], Dir.children(dir))
    end
  end

  def test_save_after_removing_an_entry_without_a_local_header
    good = local_header(0, 'hello'.b) + 'hello'.b
    bad = "\0".b * 40
    central = central_header('good', 0, 'hello'.b) +
              central_header('bad', good.bytesize, 'lost!'.b)
    data = good + bad + central + eocd(2, central.bytesize, good.bytesize + bad.bytesize)

    zip_file = ::Zip::File.open_buffer(::StringIO.new(data))
    assert_equal('hello', zip_file.read('good'))

    zip_file.comment = 'changed'
    error = assert_raises(::Zip::InvalidEntryError) { zip_file.write_buffer }
    assert_equal('bad', error.entry_name)

    zip_file.remove('bad')
    saved = ::Zip::File.open_buffer(zip_file.write_buffer)
    assert_equal(['good'], saved.entries.map(&:name))
    assert_equal('hello', saved.read('good'))
  end

  def test_read_archive_whose_entries_fill_the_central_directory
    assert_equal(%w[a.txt b.txt run.sh], entry_names(three_entry_archive))
    assert_empty(entry_names(eocd(0, 0, 0)))
  end

  # Other tools find entries in these archives that we would miss.
  def test_read_archive_with_entries_that_would_be_missed_raises
    records = three_central_headers
    first = records.first.bytesize
    size = records.sum(&:bytesize)
    offset = three_local_entries.bytesize
    damaged = records.join
    damaged[first, 4] = 'XXXX'

    {
      'data in front'            => "\0".b + three_entry_archive,
      'count too low'            => three_entry_archive(count: 2),
      'count of zero'            => three_entry_archive(count: 0),
      'damaged second record'    => three_entry_archive(central: damaged),
      'offset past first record' => three_entry_archive(count: 2, offset: offset + first),
      'size too small'           => three_entry_archive(size: size - 1),
      'size too big'             => three_entry_archive(size: size + 1),
      'gap before the EOCD'      => three_entry_archive(gap: "\0".b * 4)
    }.each do |description, data|
      assert_inconsistent(data, description)
    end
  end

  # A Zip64 EOCD can be present even if nothing in the EOCD defers to it, and
  # then other tools might use either of them.
  def test_read_unneeded_zip64_eocd_that_agrees
    size = three_central_headers.sum(&:bytesize)
    offset = three_local_entries.bytesize
    record = zip64_eocd_record(count: 3, size: size, offset: offset)
    data = three_entry_archive(gap: record + zip64_locator(offset + size))

    assert_equal(%w[a.txt b.txt run.sh], entry_names(data))
    assert_equal(3, ::Zip::CentralDirectory.new.count_entries(StringIO.new(data)))
  end

  def test_read_unneeded_zip64_eocd_that_disagrees_raises
    size = three_central_headers.sum(&:bytesize)
    offset = three_local_entries.bytesize
    good = { count: 3, size: size, offset: offset }

    [{ count: 2 }, { size: size - 1 }, { offset: offset + 1 }].each do |change|
      record = zip64_eocd_record(**good, **change)
      data = three_entry_archive(gap: record + zip64_locator(offset + size))

      assert_inconsistent(data, change.inspect)
      assert_raises(::Zip::Error) { ::Zip::CentralDirectory.new.count_entries(StringIO.new(data)) }
    end
  end

  # The Zip64 EOCD can be bigger than its fixed part, so it is not always
  # directly before its locator, and we can find it even if that is wrong.
  def test_read_zip64_eocd_with_extensible_data
    size = three_central_headers.sum(&:bytesize)
    offset = three_local_entries.bytesize
    record = zip64_eocd_record(44 + 12, count: 3, size: size, offset: offset) + ("\0".b * 12)

    [offset + size, 0].each do |location|
      data = three_local_entries + three_central_headers.join + record +
             zip64_locator(location) + zip64_eocd

      assert_equal(%w[a.txt b.txt run.sh], entry_names(data))
    end
  end

  # The EOCD describes one entry, whose comment runs up to the EOCD. That
  # comment holds the other two entries, and a Zip64 EOCD that describes all
  # three. Some tools find a Zip64 EOCD from its locator, and others look
  # directly before the locator, whatever it says.
  def test_read_unneeded_zip64_eocd_hidden_in_an_entry_comment_raises
    first, *others = three_central_headers
    offset = three_local_entries.bytesize
    size = three_central_headers.sum(&:bytesize)
    record = zip64_eocd_record(count: 3, size: size, offset: offset)

    [offset + size, 0, 0xFFFFFFFFFFFFFFFF].each do |location|
      hidden = others.join + record + zip64_locator(location)
      central = first.dup
      central[32, 2] = [hidden.bytesize].pack('v') # The comment length.
      data = three_entry_archive(count: 1, central: central + hidden)

      assert_inconsistent(data, "locator pointing at #{location}")
    end
  end

  # As above, but here the EOCD does need a Zip64 EOCD. There are two, and the
  # locator does not point at the one that is directly before it.
  def test_read_two_zip64_eocds_that_disagree_raises
    first, *others = three_central_headers
    offset = three_local_entries.bytesize
    size = three_central_headers.sum(&:bytesize)
    all = zip64_eocd_record(count: 3, size: size, offset: offset)
    hidden = others.join + all
    central = first.dup
    central[32, 2] = [hidden.bytesize].pack('v') # The comment length.
    central += hidden
    one = zip64_eocd_record(count: 1, size: central.bytesize, offset: offset)
    data = three_local_entries + central + one + zip64_locator(offset + size) + zip64_eocd

    assert_inconsistent(data)
  end

  # Without a locator directly before the EOCD, some tools use what the EOCD
  # does say, so we must not find a different directory from another locator.
  def test_read_zip64_eocd_locator_not_directly_before_the_eocd_raises
    records = three_central_headers
    first = records.first
    offset = three_local_entries.bytesize
    decoy = first +
            zip64_eocd_record(count: 1, size: first.bytesize, offset: offset) +
            zip64_locator(offset + first.bytesize)
    data = three_local_entries + decoy + records.join +
           eocd(0xFFFF, records.sum(&:bytesize), offset + decoy.bytesize)

    assert_inconsistent(data)
  end

  def test_commit_archive_with_data_in_front_raises
    data = "\0".b + three_entry_archive

    Dir.mktmpdir do |dir|
      path = ::File.join(dir, 'test.zip')
      ::File.binwrite(path, data)

      assert_raises(::Zip::Error) do
        ::Zip::File.open(path) { |zip_file| zip_file.comment = 'changed' }
      end

      assert_equal(data, ::File.binread(path))
      assert_equal(['test.zip'], Dir.children(dir))
    end
  end

  private

  def entry_names(data)
    ::Zip::File.open_buffer(::StringIO.new(data)).entries.map(&:name)
  end

  def assert_inconsistent(data, message = nil)
    assert_raises(::Zip::Error, message) { entry_names(data) }
  end

  def three_local_entries
    (local_header(0, 'hello'.b) + 'hello'.b) * 3
  end

  def three_central_headers
    length = three_local_entries.bytesize / 3
    %w[a.txt b.txt run.sh].each_with_index.map do |name, i|
      central_header(name, i * length, 'hello'.b).b
    end
  end

  # An archive of three entries that is consistent unless told otherwise.
  # `gap` is put between the central directory and the EOCD.
  def three_entry_archive(count: 3, central: three_central_headers.join, gap: ''.b,
                          size: central.bytesize, offset: three_local_entries.bytesize)
    three_local_entries + central + gap + eocd(count, size, offset)
  end

  # Entries that all point at the same data, which has no local header.
  def archive_without_local_headers(count)
    payload = 'A'.b * 100
    region = ("\0".b * ::Zip::LOCAL_ENTRY_STATIC_HEADER_LENGTH) + payload
    central = (0...count).map { |i| central_header(format('%05d', i), 0, payload) }.join
    region + central + eocd(count, central.bytesize, region.bytesize)
  end

  def unknown_extra_field(length)
    "\x77\x77".b + [length].pack('v') + ("\0".b * length)
  end

  # A local header for a one-byte name, 'a', with optional stored data.
  def local_header(extra_length, data = ''.b)
    "PK\x03\x04".b +
      [20, 0, 0, 0, DOS_DATE, Zlib.crc32(data), data.bytesize, data.bytesize, 1, extra_length].pack('vvvvvVVVvv') + 'a'.b
  end

  def central_header(name, offset, data = ''.b)
    "PK\x01\x02".b +
      [20, 20, 0, 0, 0, DOS_DATE, Zlib.crc32(data), data.bytesize, data.bytesize, name.bytesize,
       0, 0, 0, 0, 0, offset].pack('vvvvvvVVVvvvvvVV') + name
  end

  def eocd(count, size, offset)
    "PK\x05\x06".b + [0, 0, count, count, size, offset, 0].pack('vvvvVVv')
  end

  # A Zip64 EOCD, by default for an archive with no entries.
  def zip64_eocd_record(record_size = 44, count: 0, size: 0, offset: 0)
    [0x06064b50, record_size, 45, 45, 0, 0, count, count, size, offset].pack('VQ<vvVVQ<Q<Q<Q<')
  end

  def zip64_locator(offset)
    [0x07064b50, 0, offset, 1].pack('VVQ<V')
  end

  # An EOCD that defers to a Zip64 EOCD.
  def zip64_eocd
    eocd(0xFFFF, 0xFFFFFFFF, 0xFFFFFFFF)
  end

  # `head`, then padding, then a Zip64 EOCD locator that points at `offset`,
  # and an EOCD that defers to the Zip64 EOCD.
  def zip64_end_records(head, offset)
    head + ("\0".b * FAR_PADDING) + zip64_locator(offset) + zip64_eocd
  end

  def archive_with_shared_local_header(count, extra, prefix: false)
    local = local_header(extra.bytesize) + extra
    local = DATA_DESCRIPTOR_PREFIX + local if prefix
    offset = prefix ? 1 : 0
    central = (0...count).map { |i| central_header(format('%05d', i), offset) }.join
    local + central + eocd(count, central.bytesize, local.bytesize)
  end
end
