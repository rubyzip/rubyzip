# frozen_string_literal: true

require 'fileutils'
require 'forwardable'

require_relative 'test_helper'
require_relative 'helpers/assert_entry'
require_relative 'helpers/common_zipfile_fixtures'
require_relative 'helpers/zip_entry_data'

class ZipFileTest < Minitest::Test
  include CommonZipFileFixture
  include ZipEntryData

  # Random, so that they are too big to be read all at once if deflated.
  STREAM_CONTENTS = {
    'a.bin' => Random.new(1).bytes(150_000),
    'b.bin' => Random.new(2).bytes(200_000)
  }.freeze

  # An IO-like object that shares its position with its duplicates.
  class WrappedIO
    extend Forwardable

    def_delegators :@io, :tell, :seek, :read, :eof, :eof?, :close, :size

    def initialize(io)
      @io = io
    end
  end

  # Every byte in the underlying string is inverted.
  class InvertedStringIO < ::StringIO
    def read(...)
      super&.bytes&.map { |b| b ^ 0xFF }&.pack('C*')
    end
  end

  OK_DELETE_FILE = 'test/data/generated/okToDelete.txt'
  OK_DELETE_MOVED_FILE = 'test/data/generated/okToDeleteMoved.txt'

  def teardown
    ::Zip.reset!
  end

  def test_create_from_scratch_to_buffer
    comment = 'a short comment'

    buffer = ::Zip::File.open_buffer(create: true) do |zf|
      zf.get_output_stream('myFile') { |os| os.write 'myFile contains just this' }
      zf.mkdir('dir1')
      zf.comment = comment
    end

    ::File.binwrite(EMPTY_FILENAME, buffer.string)

    zf_read = ::Zip::File.new(EMPTY_FILENAME)
    assert_equal(comment, zf_read.comment)
    assert_equal(2, zf_read.entries.length)
  end

  def test_create_from_scratch
    comment = 'a short comment'

    zf = ::Zip::File.new(EMPTY_FILENAME, create: true)
    zf.get_output_stream('myFile') { |os| os.write 'myFile contains just this' }
    zf.mkdir('dir1')
    zf.comment = comment
    zf.close

    zf_read = ::Zip::File.new(EMPTY_FILENAME)
    assert_equal(comment, zf_read.comment)
    assert_equal(2, zf_read.entries.length)
  end

  def test_get_input_stream_stored_with_gpflag_bit3
    ::Zip::File.open('test/data/gpbit3stored.zip') do |zf|
      zis = zf.get_input_stream('file1.txt')

      error = assert_raises(::Zip::StreamingError) do
        zis.get_next_entry
      end
      assert_match(/file1\.txt/, error.message)
      assert_equal('file1.txt', error.entry.name)

      zf.get_input_stream('file2.txt')
    end
  end

  def test_get_output_stream
    count = nil
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      count = zf.size
      zf.get_output_stream('new_entry.txt') do |os|
        os.write 'Putting stuff in new_entry.txt'
      end
      assert_equal(count + 1, zf.size)
      assert_equal('Putting stuff in new_entry.txt', zf.read('new_entry.txt'))

      # Use the non-block version of `get_output_stream` not tested elsewhere.
      ostream =
        zf.get_output_stream(zf.get_entry('test/data/generated/empty.txt'))
      ostream.write 'Putting stuff in data/generated/empty.txt'
      ostream.close

      assert_equal(count + 1, zf.size)
      assert_equal('Putting stuff in data/generated/empty.txt', zf.read('test/data/generated/empty.txt'))

      custom_entry_args = {
        comment: TEST_COMMENT, compressed_size: TEST_COMPRESSED_SIZE,
        crc: TEST_CRC, compression_method: ::Zip::COMPRESSION_METHOD_STORE,
        compression_level: ::Zlib::BEST_SPEED, size: TEST_SIZE, time: TEST_TIME
      }
      zf.get_output_stream(
        'entry_with_custom_args.txt', **custom_entry_args
      ) do |os|
        os.write 'Some data'
      end

      assert_equal(count + 2, zf.size)
      entry = zf.get_entry('entry_with_custom_args.txt')
      assert_equal(custom_entry_args[:comment], entry.comment)
      assert_equal(custom_entry_args[:compressed_size], entry.compressed_size)
      assert_equal(custom_entry_args[:crc], entry.crc)
      assert_equal(
        custom_entry_args[:compression_method], entry.compression_method
      )
      assert_equal(
        custom_entry_args[:compression_level], entry.compression_level
      )
      assert_equal(custom_entry_args[:size], entry.size)

      # Reverse times when testing because we need to use DOSTime#== for the
      # comparison, not Time#==.
      assert_equal(entry.time, custom_entry_args[:time])

      zf.get_output_stream('entry.bin') do |os|
        os.write(::File.binread('test/data/generated/5entry.zip'))
      end
    end

    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(count + 3, zf.size)
      assert_equal('Putting stuff in new_entry.txt', zf.read('new_entry.txt'))
      assert_equal('Putting stuff in data/generated/empty.txt', zf.read('test/data/generated/empty.txt'))
      assert_equal(File.binread('test/data/generated/5entry.zip'), zf.read('entry.bin'))
    end
  end

  def test_get_output_stream_with_entry
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      time = Time.new(1999, 12, 31)

      ::Zip::File.open(test_zip, create: true) do |zip|
        entry = ::Zip::Entry.new(zip.name, 'entry.txt', time: time)
        zip.get_output_stream(entry) { |out| out.puts 'CONTENT!' }
      end

      ::Zip::File.open(test_zip) do |zip|
        # Reverse times when testing because we need to use DOSTime#== for the
        # comparison, not Time#==.
        assert_equal(zip.get_entry('entry.txt').time, time)
      end
    end
  end

  def test_new_with_io_opened_non_binary_mode
    File.open('test/data/test.xlsx') do |io|
      refute(io.binmode?) # We open in non-binmode on purpose.
      Zip::File.new(io, buffer: true) do |zip_io|
        # left empty on purpose
      end
    end
  end

  def test_open_buffer_with_string
    data = File.read('test/data/rubycode.zip', mode: 'rb')
    string = data.dup

    ::Zip::File.open_buffer string do |zf|
      assert zf.entries.map(&:name).include?('zippedruby1.rb')
    end

    # Ensure the buffer hasn't changed.
    assert_equal(data, string)
  end

  def test_open_buffer_with_stringio
    data = File.read('test/data/rubycode.zip', mode: 'rb')
    string_io = StringIO.new(data.dup)

    ::Zip::File.open_buffer string_io do |zf|
      assert zf.entries.map(&:name).include?('zippedruby1.rb')
    end

    # Ensure the buffer hasn't changed.
    assert_equal(data, string_io.string)
  end

  def test_close_buffer_with_stringio
    string_io = StringIO.new File.read('test/data/rubycode.zip', mode: 'rb')
    zf = ::Zip::File.open_buffer string_io
    assert_nil zf.close
  end

  def test_open_buffer_no_op_does_not_change_file
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      FileUtils.cp 'test/data/rubycode.zip', test_zip

      # NOTE: this may change the file if it is opened with r+b instead of rb.
      # The 'extra fields' in this particular zip file get reordered.
      File.open(test_zip, 'rb') do |file|
        Zip::File.open_buffer(file) do
          nil # do nothing
        end
      end

      assert_equal \
        File.binread('test/data/rubycode.zip'),
        File.binread(test_zip)
    end
  end

  def test_open_buffer_close_does_not_change_file
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      FileUtils.cp 'test/data/rubycode.zip', test_zip

      File.open(test_zip, 'rb') do |file|
        zf = Zip::File.open_buffer(file)
        refute zf.commit_required?
        assert_nil zf.close
      end

      assert_equal \
        File.binread('test/data/rubycode.zip'),
        File.binread(test_zip)
    end
  end

  def test_open_buffer_with_io_and_block
    File.open('test/data/rubycode.zip') do |io|
      refute(io.binmode?) # We open in non-binmode on purpose.
      Zip::File.open_buffer(io) do |zip_io|
        # left empty on purpose
      end
    end
  end

  def test_open_buffer_without_block
    string_io = StringIO.new File.read('test/data/rubycode.zip', mode: 'rb')
    zf = ::Zip::File.open_buffer string_io
    assert zf.entries.map(&:name).include?('zippedruby1.rb')
  end

  def test_open_buffer_without_block_write_buffer_does_nothing
    data = File.read('test/data/rubycode.zip', mode: 'rb')
    string_io = StringIO.new(data.dup)

    zf = ::Zip::File.open_buffer(string_io)
    assert zf.entries.map(&:name).include?('zippedruby1.rb')

    # Ensure the buffer isn't changed.
    assert_same(string_io, zf.write_buffer(string_io))
    assert_equal(data, string_io.string)
  end

  # Read every entry of a zip archive, both by streaming through its local
  # headers and via its central directory, so that damage to either is caught.
  def assert_zip_contents(expected, zip_data)
    streamed = {}
    ::Zip::InputStream.open(::StringIO.new(zip_data)) do |zis|
      while (entry = zis.get_next_entry)
        streamed[entry.name] = zis.read
      end
    end
    assert_equal(expected, streamed)

    from_cdir = {}
    ::Zip::File.open_buffer(zip_data) do |zf|
      zf.each { |entry| from_cdir[entry.name] = entry.get_input_stream(&:read) }
    end
    assert_equal(expected, from_cdir)
  end

  def zip64_sample_contents
    contents = {}
    ::Zip::File.open('test/data/zip64-sample.zip') do |zf|
      zf.each { |entry| contents[entry.name] = entry.get_input_stream(&:read) }
    end
    contents
  end

  def test_open_buffer_with_string_add_entry
    expected = zip64_sample_contents.merge('new.txt' => 'hi')
    string = ::File.binread('test/data/zip64-sample.zip')

    buffer = ::Zip::File.open_buffer(string) do |zf|
      zf.get_output_stream('new.txt') { |os| os << 'hi' }
    end

    assert_zip_contents(expected, buffer.string)
    assert_equal(buffer.string, string) # The string is updated in place.
  end

  def test_open_buffer_with_stringio_add_entry
    expected = zip64_sample_contents.merge('new.txt' => 'hi')
    string_io = ::StringIO.new(::File.binread('test/data/zip64-sample.zip'))

    ::Zip::File.open_buffer(string_io) do |zf|
      zf.get_output_stream('new.txt') { |os| os << 'hi' }
    end

    assert_zip_contents(expected, string_io.string)
  end

  def test_open_buffer_with_stringio_remove_entry
    expected = zip64_sample_contents.except('word_file_test.rb')
    data = ::File.binread('test/data/zip64-sample.zip')
    string_io = ::StringIO.new(data.dup)

    ::Zip::File.open_buffer(string_io) do |zf|
      zf.remove('word_file_test.rb')
    end

    assert_zip_contents(expected, string_io.string)
    assert_operator(string_io.string.bytesize, :<, data.bytesize)
  end

  def test_open_buffer_with_file_remove_entry
    expected = zip64_sample_contents.except('word_file_test.rb')

    Dir.mktmpdir do |tmp|
      test_zip = ::File.join(tmp, 'test.zip')
      FileUtils.cp 'test/data/zip64-sample.zip', test_zip

      ::File.open(test_zip, 'r+b') do |file|
        ::Zip::File.open_buffer(file) do |zf|
          zf.remove('word_file_test.rb')
        end
      end

      assert_zip_contents(expected, ::File.binread(test_zip))
    end
  end

  def test_write_buffer_to_source_stringio
    expected = zip64_sample_contents.merge('new.txt' => 'hi')
    string_io = ::StringIO.new(::File.binread('test/data/zip64-sample.zip'))

    zf = ::Zip::File.open_buffer(string_io)
    zf.get_output_stream('new.txt') { |os| os << 'hi' }

    assert_same(string_io, zf.write_buffer(string_io))
    assert_zip_contents(expected, string_io.string)

    # The Zip::File must still be usable after writing over its own source.
    refute(zf.commit_required?)
    expected.each do |name, content|
      assert_equal(content, zf.read(name))
    end
  end

  def test_open_file_with_max_length_comment
    # Should not raise any errors.
    Zip::File.open('test/data/max_length_file_comment.zip') do |zf|
      assert_equal(1, zf.size)
      assert_equal(65_535, zf.comment.length)
    end
  end

  def test_open_zip64_file_with_max_length_comment
    # Should not raise any errors.
    Zip::File.open('test/data/zip64_max_length_file_comment.zip') do |zf|
      assert_equal(2, zf.size)
      assert_equal(65_535, zf.comment.length)
    end
  end

  def test_count_entries
    [
      ['test/data/osx-archive.zip', 4],
      ['test/data/zip64-sample.zip', 2],
      ['test/data/max_length_file_comment.zip', 1],
      ['test/data/100000-files.zip', 100_000]
    ].each do |filename, num_entries|
      assert_silent do
        assert_equal(num_entries, ::Zip::File.count_entries(filename))
      end

      ::File.open(filename, 'rb') do |f|
        assert_equal(num_entries, ::Zip::File.count_entries(f))

        f.seek(0)
        s = StringIO.new(f.read)
        assert_equal(num_entries, ::Zip::File.count_entries(s))
      end
    end
  end

  def test_warn_count_entries_with_too_high_number_of_entries_declared
    assert_output('', /Zip consistency problem:/) do
      Zip::File.count_entries('test/data/zipWithTooBigCDirSizeField.zip')
    end

    assert_output('', /Zip consistency problem:/) do
      Zip::File.count_entries('test/data/zipWithTooBigCDirSizeField64.zip')
    end
  end

  def test_error_count_entries_with_too_high_number_of_entries_declared
    Zip.validate_declared_number_of_entries = true

    assert_raises(::Zip::EntryNumberMismatchError) do
      Zip::File.count_entries('test/data/zipWithTooBigCDirSizeField.zip')
    end

    assert_raises(::Zip::EntryNumberMismatchError) do
      Zip::File.count_entries('test/data/zipWithTooBigCDirSizeField64.zip')
    end
  end

  def test_cleans_up_tempfiles_after_close
    zf = ::Zip::File.new(EMPTY_FILENAME, create: true)
    zf.get_output_stream('myFile') do |os|
      @tempfile_path = os.path
      os.write 'myFile contains just this'
    end

    assert_equal(true, File.exist?(@tempfile_path))

    zf.close

    assert_equal(false, File.exist?(@tempfile_path))
  end

  def test_add_different_compression
    src_file = 'test/data/file2.txt'
    entry_name = 'newEntryName.rb'
    files = [
      ['test/data/fast_comp.zip', Zlib::BEST_SPEED],
      ['test/data/default_comp.zip', Zlib::DEFAULT_COMPRESSION],
      ['test/data/best_comp.zip', Zlib::BEST_COMPRESSION]
    ]
    sizes = []

    files.each do |name, comp|
      zf = ::Zip::File.new(name, create: true, compression_level: comp)

      zf.add(entry_name, src_file)
      zf.close

      zf_read = ::Zip::File.new(name)
      entry = zf_read.entries.first
      assert_equal(File.size(src_file), entry.size)
      refute(entry.zip64?) # No ZIP64 extra as we know the entry size here.
      AssertEntry.assert_contents(
        src_file, zf_read.get_input_stream(entry.name, &:read)
      )
      sizes << entry.compressed_size
      zf_read.close

      ::File.delete(name)
    end

    assert(sizes[0] > sizes[1])
    assert(sizes[1] > sizes[2])
  end

  def test_add_different_compression_as_default
    src_file = 'test/data/file2.txt'
    entry_name = 'newEntryName.rb'
    files = [
      ['test/data/fast_comp.zip', Zlib::BEST_SPEED],
      ['test/data/default_comp.zip', Zlib::DEFAULT_COMPRESSION],
      ['test/data/best_comp.zip', Zlib::BEST_COMPRESSION]
    ]
    sizes = []

    files.each do |name, comp|
      ::Zip.default_compression = comp
      zf = ::Zip::File.new(name, create: true)

      zf.add(entry_name, src_file)
      zf.close

      zf_read = ::Zip::File.new(name)
      entry = zf_read.entries.first
      assert_equal(File.size(src_file), entry.size)
      refute(entry.zip64?) # No ZIP64 extra as we know the entry size here.
      AssertEntry.assert_contents(
        src_file, zf_read.get_input_stream(entry.name, &:read)
      )
      sizes << entry.compressed_size
      zf_read.close

      ::File.delete(name)
    end

    assert(sizes[0] > sizes[1])
    assert(sizes[1] > sizes[2])
  end

  def test_add_stored
    src_file = 'test/data/file2.txt'
    entry_name = 'newEntryName.rb'
    assert(::File.exist?(src_file))
    zf = ::Zip::File.new(EMPTY_FILENAME, create: true)
    zf.add_stored(entry_name, src_file)
    zf.close

    zf_read = ::Zip::File.new(EMPTY_FILENAME)
    entry = zf_read.entries.first
    assert_equal('', zf_read.comment)
    assert_equal(1, zf_read.entries.length)
    assert_equal(entry_name, entry.name)
    assert_equal(File.size(src_file), entry.size)
    assert_equal(entry.size, entry.compressed_size)
    assert_equal(::Zip::Entry::STORED, entry.compression_method)
    refute(entry.zip64?) # No ZIP64 extra as we know the entry size here.
    AssertEntry.assert_contents(src_file,
                                zf_read.get_input_stream(entry_name, &:read))
  end

  def test_recover_permissions_after_add_files_to_archive
    # Windows NT does not support granular permissions
    skip if Zip::RUNNING_ON_WINDOWS

    src_zip = TEST_ZIP.zip_name
    assert(::File.exist?(src_zip))

    ::File.chmod(0o664, src_zip)
    assert_equal(0o100664, ::File.stat(src_zip).mode)

    zf = ::Zip::File.new(src_zip, create: true)
    zf.add('newEntryName.rb', 'test/data/file2.txt')
    zf.close

    assert_equal(0o100664, ::File.stat(src_zip).mode)
  end

  def test_add_existing_entry_name
    error = assert_raises(::Zip::EntryExistsError) do
      ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
        zf.add(zf.entries.first.name, 'test/data/file2.txt')
      end
    end
    assert_match(/'add'/, error.message)
  end

  def test_add_existing_entry_name_replace
    called = false
    replaced_entry = nil
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      replaced_entry = zf.entries.first.name
      zf.add(replaced_entry, 'test/data/file2.txt') do
        called = true
        true
      end
    end
    assert(called)
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_contains(zf, replaced_entry, 'test/data/file2.txt')
    end
  end

  def test_add_existing_entry_name_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      name = zf.entries.first.name
      count_before = zf.size
      zf.add(name, 'test/data/file2.txt') { true }

      assert_equal(count_before + 1, zf.size)
      assert_equal(2, zf.find_entry(name).size)
    end
  end

  def test_add_directory
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      zf.add(TestFiles::EMPTY_TEST_DIR, TestFiles::EMPTY_TEST_DIR)
    end

    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      dir_entry = zf.entries.detect do |e|
        e.name == "#{TestFiles::EMPTY_TEST_DIR}/"
      end

      assert(dir_entry.directory?)
      refute(dir_entry.zip64?) # No ZIP64 extra as we know the entry size here.
    end
  end

  def test_mkdir
    buffer = ::Zip::File.open_buffer(create: true) do |zf|
      # Add a directory with no slash.
      zf.mkdir('dir')

      # Add it again.
      assert_raises(Errno::EEXIST) do
        zf.mkdir('dir')
      end

      # Add it with a slash.
      assert_raises(Errno::EEXIST) do
        zf.mkdir('dir/')
      end

      # Add a directory with a slash.
      zf.mkdir('folder/')

      # Add it again.
      assert_raises(Errno::EEXIST) do
        zf.mkdir('folder/')
      end

      # Add it without a slash.
      assert_raises(Errno::EEXIST) do
        zf.mkdir('folder')
      end
    end

    ::Zip::File.open_buffer(buffer) do |zf|
      ['dir/', 'dir', 'folder/', 'folder'].each do |dir|
        entry = zf.find_entry(dir)

        assert(entry.directory?)
        refute(entry.zip64?)
      end
    end
  end

  def test_mkdir_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.mkdir('dir')

      # Still correctly detects a real collision...
      assert_raises(Errno::EEXIST) do
        zf.mkdir('dir')
      end

      # ...and doesn't falsely raise for a brand-new name (regression test
      # for find_entry returning a truthy empty Array when nothing matches).
      zf.mkdir('other_dir')
      assert(zf.find_entry('other_dir/').first.directory?)
    end
  end

  def test_remove
    entry, *remaining = TEST_ZIP.entry_names

    FileUtils.cp(TestZipFile::TEST_ZIP2.zip_name, TEST_ZIP.zip_name)

    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    assert(zf.entries.map(&:name).include?(entry))
    zf.remove(entry)
    assert(!zf.entries.map(&:name).include?(entry))
    assert_equal(zf.entries.map(&:name).sort, remaining.sort)
    zf.close

    zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
    assert(!zf_read.entries.map(&:name).include?(entry))
    assert_equal(zf_read.entries.map(&:name).sort, remaining.sort)
    zf_read.close
  end

  def test_remove_by_name_removes_all_matches_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }
      zf.add('other.txt', 'test/data/file1.txt')

      zf.remove('dup.txt')

      assert_equal([], zf.find_entry('dup.txt'))
      assert_equal(1, zf.find_entry('other.txt').size)
    end
  end

  def test_remove_entry_object_removes_only_that_entry_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }

      target = zf.find_entry('dup.txt').last
      zf.remove(target)

      remaining = zf.find_entry('dup.txt')
      assert_equal(1, remaining.size)
      refute_equal(target, remaining.first)
    end
  end

  def test_rename
    entry, * = TEST_ZIP.entry_names

    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    assert(zf.entries.map(&:name).include?(entry))

    contents = zf.read(entry)
    new_name = 'changed entry name'
    assert(!zf.entries.map(&:name).include?(new_name))

    zf.rename(entry, new_name)
    assert(zf.entries.map(&:name).include?(new_name))

    assert_equal(contents, zf.read(new_name))

    zf.close

    zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
    assert(zf_read.entries.map(&:name).include?(new_name))
    assert_equal(contents, zf_read.read(new_name))
    zf_read.close
  end

  def test_rename_by_name_renames_all_matches_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }

      zf.rename('dup.txt', 'renamed.txt')

      assert_equal([], zf.find_entry('dup.txt'))
      assert_equal(2, zf.find_entry('renamed.txt').size)
    end
  end

  def test_rename_entry_object_renames_only_that_entry_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }

      target = zf.find_entry('dup.txt').last
      zf.rename(target, 'renamed.txt')

      assert_equal(1, zf.find_entry('dup.txt').size)
      assert_equal(1, zf.find_entry('renamed.txt').size)
    end
  end

  def test_rename_with_each
    zf_name = 'test_rename_zip.zip'
    FileUtils.rm_f(zf_name)
    arr = []
    arr_renamed = []
    ::Zip::File.open(zf_name, create: true) do |zf|
      zf.mkdir('test')
      arr << 'test/'
      arr_renamed << 'Ztest/'
      %w[a b c d].each do |f|
        zf.get_output_stream("test/#{f}") { |file| file.puts 'aaaa' }
        arr << "test/#{f}"
        arr_renamed << "Ztest/#{f}"
      end
    end
    zf = ::Zip::File.open(zf_name)
    assert_equal(zf.entries.map(&:name), arr)
    zf.close
    Zip::File.open(zf_name) do |z|
      z.each do |f|
        z.rename(f, "Z#{f.name}")
      end
    end
    zf = ::Zip::File.open(zf_name)
    assert_equal(zf.entries.map(&:name), arr_renamed)
    zf.close
    FileUtils.rm_f(zf_name)
  end

  def test_rename_to_existing_entry
    old_entries = nil
    ::Zip::File.open(TEST_ZIP.zip_name) { |zf| old_entries = zf.entries }

    error = assert_raises(::Zip::EntryExistsError) do
      ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
        zf.rename(zf.entries[0], zf.entries[1].name)
      end
    end
    assert_match(/'rename'/, error.message)

    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(old_entries.sort.map(&:name), zf.entries.sort.map(&:name))
    end
  end

  def test_rename_to_existing_entry_overwrite
    old_entries = nil
    ::Zip::File.open(TEST_ZIP.zip_name) { |zf| old_entries = zf.entries }

    called = false
    new_entry_name = nil
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      new_entry_name = zf.entries[0].name
      zf.rename(zf.entries[0], zf.entries[1].name) do
        called = true
        true
      end
    end

    assert(called)
    old_entries.delete_if { |e| e.name == new_entry_name }
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(old_entries.sort.map(&:name),
                   zf.entries.sort.map(&:name))
    end
  end

  def test_rename_non_entry
    non_entry = 'bogusEntry'
    target_entry = 'target_entryName'
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    assert(!zf.entries.include?(non_entry))
    assert_raises(Errno::ENOENT) { zf.rename(non_entry, target_entry) }
    zf.commit
    assert(!zf.entries.include?(target_entry))
  ensure
    zf.close
  end

  def test_rename_entry_to_existing_entry
    entry1, entry2, * = TEST_ZIP.entry_names
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    error = assert_raises(::Zip::EntryExistsError) do
      zf.rename(entry1, entry2)
    end
    assert_match(/'rename'/, error.message)
  ensure
    zf.close
  end

  def test_replace
    replace_entry = TEST_ZIP.entry_names[2]
    replace_src = 'test/data/file2.txt'
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    zf.replace(replace_entry, replace_src)

    zf.close
    zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
    AssertEntry.assert_contents(
      replace_src,
      zf_read.get_input_stream(replace_entry, &:read)
    )
    AssertEntry.assert_contents(
      TEST_ZIP.entry_names[0],
      zf_read.get_input_stream(TEST_ZIP.entry_names[0], &:read)
    )
    AssertEntry.assert_contents(
      TEST_ZIP.entry_names[1],
      zf_read.get_input_stream(TEST_ZIP.entry_names[1], &:read)
    )
    AssertEntry.assert_contents(
      TEST_ZIP.entry_names[3],
      zf_read.get_input_stream(TEST_ZIP.entry_names[3], &:read)
    )
    zf_read.close
  end

  def test_replace_non_entry
    replace_entry = 'nonExistingEntryname'
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_raises(Errno::ENOENT) do
        zf.replace(replace_entry, 'test/data/file2.txt')
      end
    end
  end

  def test_commit
    new_name = 'renamedFirst'
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    old_name = zf.entries.first
    zf.rename(old_name, new_name)
    zf.commit

    zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
    refute_nil(zf_read.entries.detect { |e| e.name == new_name })
    assert_nil(zf_read.entries.detect { |e| e.name == old_name })
    zf_read.close

    zf.close
    res = system("unzip -tqq #{TEST_ZIP.zip_name}")
    assert_equal(res, true)
  end

  def test_commit_preserves_options
    zip_file = 'test/data/generated/preserve_options.zip'
    ::Zip::File.open(zip_file, create: true, compression_level: 8) do |zf|
      assert(zf.commit_required?)
      zf.commit
      assert_equal(8, zf.instance_variable_get(:@compression_level))
      refute(zf.commit_required?)
    end
  end

  # `gpbit3stored.zip` has data descriptors after its entries, and we don't write them.
  def test_commit_clears_data_descriptor_flag
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      FileUtils.cp('test/data/gpbit3stored.zip', test_zip)

      contents = ::Zip::File.open(test_zip) do |zf|
        zf.get_output_stream('new.txt') { |f| f.write('new') }
        zf.entries.reject { |e| e.name == 'new.txt' }.to_h { |e| [e.name, zf.read(e)] }
      end

      ::Zip::File.open(test_zip) do |zf|
        assert_equal(contents.size + 1, zf.size)
        zf.each { |entry| assert_equal(0, entry.gp_flags & 0b1000, entry.name) }
      end

      ::Zip::InputStream.open(test_zip) do |zis|
        while (entry = zis.get_next_entry)
          assert_equal(0, entry.gp_flags & 0b1000, entry.name)
          assert_equal(contents.fetch(entry.name, 'new'), zis.read)
        end
      end
    end
  end

  # The password check depends on the flag here, so it has to stay.
  def test_commit_keeps_data_descriptor_flag_with_traditional_encryption
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      encrypter = ::Zip::TraditionalEncrypter.new('password')
      ::Zip::OutputStream.open(test_zip, encrypter: encrypter) do |zos|
        zos.put_next_entry('secret.txt')
        zos.write('secret')
      end

      ::Zip::File.open(test_zip) do |zf|
        zf.get_output_stream('new.txt') { |f| f.write('new') }
      end

      ::Zip::File.open(test_zip) do |zf|
        entry = zf.get_entry('secret.txt')
        assert_equal(0b1001, entry.gp_flags & 0b1001)

        decrypter = ::Zip::TraditionalDecrypter.new('password')
        assert_equal('secret', entry.get_input_stream(decrypter: decrypter, &:read))
      end
    end
  end

  # `zip-aes-256-gpbit3.zip` was made with bsdtar and has data descriptors after its entries.
  def test_commit_clears_data_descriptor_flag_with_aes_encryption
    Dir.mktmpdir do |tmp|
      test_zip = File.join(tmp, 'test.zip')
      FileUtils.cp('test/data/zip-aes-256-gpbit3.zip', test_zip)

      ::Zip::File.open(test_zip) do |zf|
        zf.get_output_stream('new.txt') { |f| f.write('new') }
      end

      decrypter = ::Zip::AESDecrypter.new('password', ::Zip::AESEncryption::STRENGTH_256_BIT)
      ::Zip::File.open(test_zip) do |zf|
        ['zip-aes-128.txt', 'zip-aes-256.txt'].each do |name|
          entry = zf.get_entry(name)
          assert_equal(0b0001, entry.gp_flags & 0b1001)

          content = ::File.binread("test/data/#{name}")
          assert_equal(content, entry.get_input_stream(decrypter: decrypter, &:read))
        end
      end
    end
  end

  def test_double_commit(filename = 'test/data/generated/double_commit_test.zip')
    ::FileUtils.touch('test/data/generated/test_double_commit1.txt')
    ::FileUtils.touch('test/data/generated/test_double_commit2.txt')
    zf = ::Zip::File.open(filename, create: true)
    zf.add('test1.txt', 'test/data/generated/test_double_commit1.txt')
    zf.commit
    refute(zf.commit_required?)
    zf.add('test2.txt', 'test/data/generated/test_double_commit2.txt')
    assert(zf.commit_required?)
    zf.commit
    refute(zf.commit_required?)
    zf.close
    zf2 = ::Zip::File.open(filename)
    refute_nil(zf2.entries.detect { |e| e.name == 'test1.txt' })
    refute_nil(zf2.entries.detect { |e| e.name == 'test2.txt' })
    res = system("unzip -tqq #{filename}")
    assert_equal(res, true)
  end

  def test_double_commit_zip64
    test_double_commit('test/data/generated/double_commit_test64.zip')
  end

  def test_write_buffer
    new_name = 'renamedFirst'
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    old_name = zf.entries.first
    zf.rename(old_name, new_name)
    buffer = zf.write_buffer(::StringIO.new)
    File.binwrite(TEST_ZIP.zip_name, buffer.string)
    zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
    refute_nil(zf_read.entries.detect { |e| e.name == new_name })
    assert_nil(zf_read.entries.detect { |e| e.name == old_name })
    zf_read.close

    # The archive has been replaced since `zf` was opened, so its entries are
    # no longer where `zf` expects them. It must not save over the new archive.
    assert_raises(::Zip::InvalidEntryError) { zf.close }
    assert_equal(buffer.string, File.binread(TEST_ZIP.zip_name))
  end

  # This test tests that after commit, you
  # can delete the file you used to add the entry to the zip file
  # with
  def test_commit_use_zip_entry
    FileUtils.cp(TestFiles::RANDOM_ASCII_FILE1, OK_DELETE_FILE)
    zf = ::Zip::File.open(TEST_ZIP.zip_name)
    zf.add('okToDelete.txt', OK_DELETE_FILE)
    assert_contains(zf, 'okToDelete.txt')
    zf.commit
    File.rename(OK_DELETE_FILE, OK_DELETE_MOVED_FILE)
    assert_contains(zf, 'okToDelete.txt', OK_DELETE_MOVED_FILE)
  end

  #  def test_close
  #    zf = ZipFile.new(TEST_ZIP.zip_name)
  #    zf.close
  #    assert_raises(IOError) {
  #      zf.extract(TEST_ZIP.entry_names.first, "hullubullu")
  #    }
  #  end

  def test_compound1
    renamed_name = 'renamed_name'
    filename_to_remove = ''

    begin
      zf = ::Zip::File.new(TEST_ZIP.zip_name)
      orig_entries = zf.entries.dup

      assert_not_contains(zf, TestFiles::RANDOM_ASCII_FILE1)
      zf.add(TestFiles::RANDOM_ASCII_FILE1,
             TestFiles::RANDOM_ASCII_FILE1)
      assert_contains(zf, TestFiles::RANDOM_ASCII_FILE1)

      entry_to_rename = zf.entries.find do |entry|
        entry.name.match('longAscii')
      end
      zf.rename(entry_to_rename, renamed_name)
      assert_contains(zf, renamed_name)

      TestFiles::BINARY_TEST_FILES.each do |filename|
        zf.add(filename, filename)
        assert_contains(zf, filename)
      end

      assert_contains(zf, orig_entries.last.to_s)
      filename_to_remove = orig_entries.map(&:to_s).find do |name|
        name.match('longBinary')
      end
      zf.remove(filename_to_remove)
      assert_not_contains(zf, filename_to_remove)
    ensure
      zf.close
    end

    begin
      zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
      assert_contains(zf_read, TestFiles::RANDOM_ASCII_FILE1)
      assert_contains(zf_read, renamed_name)
      TestFiles::BINARY_TEST_FILES.each do |filename|
        assert_contains(zf_read, filename)
      end
      assert_not_contains(zf_read, filename_to_remove)
    ensure
      zf_read.close
    end
  end

  def test_compound2
    begin
      zf = ::Zip::File.new(TEST_ZIP.zip_name)
      orig_entries = zf.entries.dup

      orig_entries.each do |entry|
        zf.remove(entry)
        assert_not_contains(zf, entry)
      end
      assert(zf.entries.empty?)

      TestFiles::ASCII_TEST_FILES.each do |filename|
        zf.add(filename, filename)
        assert_contains(zf, filename)
      end
      assert_equal(zf.entries.sort.map(&:name), TestFiles::ASCII_TEST_FILES)

      zf.rename(TestFiles::ASCII_TEST_FILES[0], 'new_name')
      assert_not_contains(zf, TestFiles::ASCII_TEST_FILES[0])
      assert_contains(zf, 'new_name')
    ensure
      zf.close
    end
    begin
      zf_read = ::Zip::File.new(TEST_ZIP.zip_name)
      ascii_files = TestFiles::ASCII_TEST_FILES.dup
      ascii_files.shift
      ascii_files.each do |filename|
        assert_contains(zf, filename)
      end

      assert_contains(zf, 'new_name')
    ensure
      zf_read.close
    end
  end

  def test_change_comment
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      zf.comment = 'my changed comment'
    end
    zf_read = ::Zip::File.open(TEST_ZIP.zip_name)
    assert_equal('my changed comment', zf_read.comment)
  end

  def test_preserve_file_order
    entry_names = nil
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      entry_names = zf.entries.map(&:to_s)
      zf.get_output_stream('a.txt') { |os| os.write 'this is a.txt' }
      zf.get_output_stream('z.txt') { |os| os.write 'this is z.txt' }
      zf.get_output_stream('k.txt') { |os| os.write 'this is k.txt' }
      entry_names << 'a.txt' << 'z.txt' << 'k.txt'
    end

    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(entry_names, zf.entries.map(&:to_s))
      entries = zf.entries.sort_by(&:name).reverse
      entries.each do |e|
        zf.remove e
        zf.get_output_stream(e) { |os| os.write 'foo' }
      end
      entry_names = entries.map(&:to_s)
    end
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(entry_names, zf.entries.map(&:to_s))
    end
  end

  def test_streaming
    fname = ::File.join(__dir__, '..', 'README.md')
    zname = 'test/data/generated/README.zip'
    Zip::File.open(zname, create: true) do |zipfile|
      zipfile.get_output_stream(File.basename(fname)) do |f|
        f.puts File.read(fname)
      end
    end

    data = nil
    File.open(zname, 'rb') do |f|
      Zip::File.open_buffer(f) do |zipfile|
        zipfile.each do |entry|
          next unless entry.name.include?('README.md')

          data = zipfile.read(entry)
        end
      end
    end
    assert data
    assert data.include?('Simonov')
  end

  def test_nonexistant_zip
    assert_raises(::Zip::Error) do
      ::Zip::File.open('fake.zip')
    end
  end

  def test_empty_zip
    assert_raises(::Zip::Error) do
      ::Zip::File.open(TestFiles::NULL_FILE)
    end
  end

  def test_empty_buffer
    ['', ::StringIO.new].each do |buffer|
      assert_raises(::Zip::Error) do
        ::Zip::File.open_buffer(buffer)
      end
    end
  end

  def test_truncated_zip
    zip_name = 'test/data/generated/truncated.zip'
    ::File.binwrite(zip_name, ::File.binread('test/data/rubycode.zip')[0...-4])

    assert_raises(::Zip::Error) do
      ::Zip::File.open(zip_name)
    end
  end

  def test_odd_extra_field
    entry_count = 0
    File.open 'test/data/oddExtraField.zip', 'rb' do |zip_io|
      Zip::File.open_buffer zip_io.read do |zip|
        zip.each do |_zip_entry|
          entry_count += 1
        end
      end
    end
    assert_equal 13, entry_count
  end

  def test_open_xls_does_not_raise_type_error
    ::Zip::File.open('test/data/test.xlsx')
  end

  def test_find_get_entry
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_nil zf.find_entry('not_in_here.txt')

      refute_nil zf.find_entry('test/data/generated/empty.txt')

      assert_raises(Errno::ENOENT) do
        zf.get_entry('not_in_here.txt')
      end

      # Should not raise anything.
      zf.get_entry('test/data/generated/empty.txt')
    end
  end

  def test_find_get_entry_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal([], zf.find_entry('not_in_here.txt'))

      matches = zf.find_entry('test/data/generated/empty.txt')
      assert_equal(1, matches.size)

      assert_raises(Errno::ENOENT) do
        zf.get_entry('not_in_here.txt')
      end

      # Should not raise anything.
      zf.get_entry('test/data/generated/empty.txt')
    end
  end

  def test_reading_existing_duplicate_names_zip_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open('test/data/DuplicateEntryNames.zip') do |zf|
      assert_equal(3, zf.size)

      matches = zf.find_entry('dup.txt')
      assert_equal(2, matches.size)
      assert_equal(["first content\n", "second content\n"],
                   matches.map { |e| zf.get_input_stream(e, &:read) })

      assert_equal("unique content\n", zf.read('unique.txt'))
    end
  end

  # With Zip.allow_duplicate_entry_names off (the default), reading a zip
  # that already contains duplicate names on disk keeps today's behavior
  # unchanged: only the last entry with a given name survives, silently.
  # This is intentional, for backwards compatibility, not an oversight.
  def test_reading_existing_duplicate_names_zip_with_duplicates_not_allowed
    Zip::File.open('test/data/DuplicateEntryNames.zip') do |zf|
      assert_equal(2, zf.size)
      assert_equal("second content\n", zf.read('dup.txt'))
    end
  end

  def test_get_input_stream_and_read_use_first_match_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }

      first_content = ::File.read('test/data/file1.txt')
      assert_equal(first_content, zf.get_input_stream('dup.txt', &:read))
      assert_equal(first_content, zf.read('dup.txt'))

      # Passing the specific Entry object targets that one instead.
      second_entry = zf.find_entry('dup.txt').last
      assert_equal(::File.read('test/data/file2.txt'),
                   zf.get_input_stream(second_entry, &:read))
    end
  end

  def test_extract_uses_first_match_with_duplicates_allowed
    Zip.allow_duplicate_entry_names = true

    buffer = Zip::File.open_buffer(create: true) do |zf|
      zf.add('dup.txt', 'test/data/file1.txt')
      zf.add('dup.txt', 'test/data/file2.txt') { true }
    end

    Dir.mktmpdir do |tmp|
      Zip::File.open_buffer(buffer) do |zf|
        zf.extract('dup.txt', destination_directory: tmp)
      end

      dest = ::File.join(tmp, 'dup.txt')
      assert_equal(::File.read('test/data/file1.txt'), ::File.read(dest))
    end
  end

  def test_commit_reuses_source_file_handle
    Dir.mktmpdir do |tmp|
      counts = [2, 50].map do |entry_count|
        path = ::File.join(tmp, "entries_#{entry_count}.zip")
        Zip::File.open(path, create: true) do |zf|
          entry_count.times { |i| zf.get_output_stream("f#{i}.txt") { |f| f.write("data #{i}") } }
        end

        opens = count_file_opens(path) do
          Zip::File.open(path) do |zf|
            zf.get_output_stream('added.txt') { |f| f.write('new') }
          end
        end

        Zip::File.open(path) do |zf|
          assert_equal(entry_count + 1, zf.entries.size)
          assert_equal('data 0', zf.read('f0.txt'))
          assert_equal('new', zf.read('added.txt'))
        end

        opens
      end

      assert_equal(counts[0], counts[1])
      assert_equal(3, counts[1])
    end
  end

  def test_write_buffer_reuses_source_file_handle_and_preserves_stringio
    Dir.mktmpdir do |tmp|
      path = ::File.join(tmp, 'buf_src.zip')
      Zip::File.open(path, create: true) do |zf|
        20.times { |i| zf.get_output_stream("f#{i}.txt") { |f| f.write("val #{i}") } }
      end

      zf = Zip::File.new(path)
      zf.get_output_stream('extra.txt') { |f| f.write('extra') }
      buffer = nil
      opens = count_file_opens(path) { buffer = zf.write_buffer }
      assert_equal(1, opens)

      source_io = StringIO.new(buffer.string)
      zf_buf = Zip::File.open_buffer(source_io)
      zf_buf.get_output_stream('second.txt') { |f| f.write('second') }
      result = zf_buf.write_buffer(::StringIO.new)
      refute(source_io.closed?)

      Zip::File.open_buffer(result) do |zf|
        assert_equal('val 19', zf.read('f19.txt'))
        assert_equal('extra', zf.read('extra.txt'))
        assert_equal('second', zf.read('second.txt'))
      end
    end
  end

  # Entry streams from the same in-memory archive must not affect each other,
  # whatever order they are opened and read in.
  def test_open_buffer_read_entries_in_turns
    [::Zip::Entry::STORED, ::Zip::Entry::DEFLATED].each do |method|
      data = archive_of(STREAM_CONTENTS, method)

      each_kind_of_buffer(data) do |source, kind|
        zf = ::Zip::File.open_buffer(source)
        streams = STREAM_CONTENTS.keys.to_h { |name| [name, zf.get_input_stream(name)] }

        assert_equal(STREAM_CONTENTS, read_in_turns(streams), "#{kind}, method #{method}")
      end
    end
  end

  def test_open_buffer_open_another_entry_before_reading
    data = archive_of(STREAM_CONTENTS, ::Zip::Entry::STORED)

    each_kind_of_buffer(data) do |source, kind|
      zf = ::Zip::File.open_buffer(source)
      stream = zf.get_input_stream('b.bin')
      zf.get_input_stream('a.bin') # Opened, but not read.

      assert_equal(STREAM_CONTENTS['b.bin'][0, 1_000], stream.read(1_000), kind)
    end
  end

  # The entries have the same size and CRC-32, so nothing else would notice if
  # the data of one were returned for the other.
  def test_open_buffer_does_not_return_another_entry_with_the_same_crc
    contents = {
      'unlisted.txt' => "this one is not list\x6C\x91\x64\xE4".b,
      'listed.txt'   => 'this file is on the list'.b
    }
    assert_equal(1, contents.values.map { |content| [content.bytesize, Zlib.crc32(content)] }.uniq.size)

    each_kind_of_buffer(archive_of(contents, ::Zip::Entry::STORED)) do |source, kind|
      zf = ::Zip::File.open_buffer(source)
      stream = zf.get_input_stream('listed.txt')
      zf.get_input_stream('unlisted.txt')

      assert_equal(contents['listed.txt'], stream.read, kind)
    end
  end

  def test_open_buffer_read_entries_listed_in_a_manifest
    random = Random.new(1)
    files = (0...50).to_h { |i| ["file-#{i}.txt", "This is file #{i}."] }
    names = files.keys * 40 # Enough that the manifest is not read all at once.
    manifest = names.map { |name| "#{random.bytes(32).unpack1('H*')} #{name}\n" }.join
    data = archive_of({ 'MANIFEST' => manifest }.merge(files), ::Zip::Entry::DEFLATED)

    [data, ::StringIO.new(data)].each do |source|
      zf = ::Zip::File.open_buffer(source)
      listed = []
      zf.get_input_stream('MANIFEST') do |stream|
        stream.each_line do |line|
          name = line.split.last
          listed << name
          assert_equal(files[name], zf.read(name))
        end
      end

      assert_equal(names, listed)
    end
  end

  def test_open_buffer_read_entries_in_threads
    data = archive_of(STREAM_CONTENTS, ::Zip::Entry::DEFLATED)

    [data, ::StringIO.new(data)].each do |source|
      zf = ::Zip::File.open_buffer(source)
      threads = STREAM_CONTENTS.map do |name, content|
        Thread.new do
          Thread.current.report_on_exception = false
          Array.new(50) { zf.read(name) == content }
        end
      end

      assert_equal([true], threads.flat_map(&:value).uniq)
    end
  end

  def test_open_buffer_extract_and_write_while_reading
    data = archive_of(STREAM_CONTENTS, ::Zip::Entry::DEFLATED)

    [data, ::StringIO.new(data)].each do |source|
      zf = ::Zip::File.open_buffer(source)
      stream = zf.get_input_stream('a.bin')
      content = stream.read(1_000)

      Dir.mktmpdir do |dir|
        zf.extract('b.bin', destination_directory: dir)
        assert_equal(STREAM_CONTENTS['b.bin'], ::File.binread(::File.join(dir, 'b.bin')))
      end
      content << stream.read(50_000)

      zf.comment = 'changed'
      assert_zip_contents(STREAM_CONTENTS, zf.write_buffer.string)
      content << stream.read

      assert_equal(STREAM_CONTENTS['a.bin'], content)
    end
  end

  def test_open_buffer_reading_does_not_move_the_source
    source = ::StringIO.new(archive_of(STREAM_CONTENTS, ::Zip::Entry::DEFLATED))
    zf = ::Zip::File.open_buffer(source)
    source.pos = 42

    assert_equal(STREAM_CONTENTS['a.bin'], zf.read('a.bin'))
    assert_equal(42, source.pos)
  end

  # A subclass of StringIO can do more than return the bytes of its string.
  def test_open_buffer_uses_overridden_methods_of_the_source
    data = archive_of(STREAM_CONTENTS, ::Zip::Entry::DEFLATED)
    source = InvertedStringIO.new(data.bytes.map { |b| b ^ 0xFF }.pack('C*'))
    zf = ::Zip::File.open_buffer(source)

    STREAM_CONTENTS.each { |name, content| assert_equal(content, zf.read(name)) }
  end

  private

  def archive_of(contents, method)
    ::Zip::OutputStream.write_buffer do |zos|
      contents.each do |name, content|
        zos.put_next_entry(name, '', ::Zip::ExtraField.new, method)
        zos << content
      end
    end.string
  end

  # Yields everything that can be passed to `open_buffer` that has no path.
  def each_kind_of_buffer(data)
    yield data.dup, 'String'
    yield data.dup.freeze, 'frozen String'
    yield ::StringIO.new(data.dup), 'StringIO'
    yield Class.new(::StringIO).new(data.dup), 'subclass of StringIO'
    yield WrappedIO.new(::StringIO.new(data.dup)), 'IO-like object'
  end

  # Reads a little from each stream at a time, until they have all ended.
  def read_in_turns(streams)
    contents = streams.transform_values { ''.b }
    until streams.values.all?(&:eof?)
      streams.each { |name, stream| contents[name] << stream.read(7_000).to_s }
    end
    contents
  end

  def count_file_opens(target_path, &block)
    opens = 0
    orig_open = ::File.method(:open)
    ::File.stub(:open, lambda { |*args, **kwargs, &blk|
      opens += 1 if args.first == target_path
      orig_open.call(*args, **kwargs, &blk)
    }, &block)
    opens
  end

  def assert_contains(zip_file, entry_name, filename = entry_name)
    refute_nil(
      zip_file.entries.detect { |e| e.name == entry_name },
      "entry #{entry_name} not in #{zip_file.entries.join(', ')} in zip file #{zip_file}"
    )
    assert_entry_contents(zip_file, entry_name, filename) if File.exist?(filename)
  end

  def assert_not_contains(zip_file, entry_name)
    assert_nil(
      zip_file.entries.detect { |e| e.name == entry_name },
      "entry #{entry_name} in #{zip_file.entries.join(', ')} in zip file #{zip_file}"
    )
  end
end
