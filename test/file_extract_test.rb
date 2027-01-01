# frozen_string_literal: true

require 'fileutils'
require 'tmpdir'

require_relative 'test_helper'
require_relative 'helpers/assert_entry'
require_relative 'helpers/common_zipfile_fixtures'

class ZipFileExtractTest < Minitest::Test
  include CommonZipFileFixture

  EXTRACTED_FILENAME = 'test/data/generated/extEntry'
  EXTRACTED_FILENAME_ABS = ::File.absolute_path(EXTRACTED_FILENAME)
  ENTRY_TO_EXTRACT, *REMAINING_ENTRIES = TEST_ZIP.entry_names.reverse

  def setup
    super
    FileUtils.rm_f(EXTRACTED_FILENAME)
  end

  def teardown
    ::Zip.reset!
  end

  def test_extract
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      zf.extract(ENTRY_TO_EXTRACT, EXTRACTED_FILENAME)

      assert(File.exist?(EXTRACTED_FILENAME))
      AssertEntry.assert_contents(EXTRACTED_FILENAME,
                                  zf.get_input_stream(ENTRY_TO_EXTRACT, &:read))

      ::File.unlink(EXTRACTED_FILENAME)

      entry = zf.get_entry(ENTRY_TO_EXTRACT)
      entry.extract(EXTRACTED_FILENAME)

      assert(File.exist?(EXTRACTED_FILENAME))
      AssertEntry.assert_contents(EXTRACTED_FILENAME,
                                  entry.get_input_stream(&:read))
    end
  end

  def test_extract_exists
    text = 'written text'
    ::File.write(EXTRACTED_FILENAME, text)

    assert_raises(::Zip::DestinationExistsError) do
      ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
        zf.extract(zf.entries.first, EXTRACTED_FILENAME)
      end
    end

    File.open(EXTRACTED_FILENAME, 'r') do |f|
      assert_equal(text, f.read)
    end
  end

  def test_extract_exists_overwrite
    text = 'written text'
    ::File.write(EXTRACTED_FILENAME, text)

    called_correctly = false
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      zf.extract(zf.entries.first, EXTRACTED_FILENAME) do |entry, extract_loc|
        called_correctly = zf.entries.first == entry &&
                           extract_loc == EXTRACTED_FILENAME_ABS
        true
      end
    end

    assert(called_correctly)
    ::File.open(EXTRACTED_FILENAME, 'r') do |f|
      assert(text != f.read)
    end
  end

  def test_extract_non_entry
    zf = ::Zip::File.new(TEST_ZIP.zip_name)
    assert_raises(Errno::ENOENT) { zf.extract('nonExistingEntry', 'nonExistingEntry') }
  ensure
    zf.close if zf
  end

  def test_extract_another_non_entry
    out_file = 'outfile'
    assert_raises(Errno::ENOENT) do
      zf = ::Zip::File.new(TEST_ZIP.zip_name)
      non_entry = 'hotdog-diddelidoo'
      assert(!zf.entries.include?(non_entry))
      zf.extract(non_entry, out_file)
      zf.close
    end
    assert(!File.exist?(out_file))
  end

  def test_extract_incorrect_size
    Zip.write_zip64_support = false

    # The uncompressed size fields in the zip file cannot be trusted. This makes
    # it harder for callers to validate the sizes of the files they are
    # extracting, which can lead to denial of service. See also
    # https://en.wikipedia.org/wiki/Zip_bomb
    Dir.mktmpdir do |tmp|
      real_zip = File.join(tmp, 'real.zip')
      fake_zip = File.join(tmp, 'fake.zip')
      file_name = 'a'
      true_size = 500_000
      fake_size = 1

      ::Zip::File.open(real_zip, create: true) do |zf|
        zf.get_output_stream(file_name) do |os|
          os.write 'a' * true_size
        end
      end

      compressed_size = nil
      ::Zip::File.open(real_zip) do |zf|
        a_entry = zf.find_entry(file_name)
        compressed_size = a_entry.compressed_size
        assert_equal true_size, a_entry.size
      end

      true_size_bytes = [compressed_size, true_size, file_name.size].pack('VVv')
      fake_size_bytes = [compressed_size, fake_size, file_name.size].pack('VVv')

      data = File.binread(real_zip)
      assert data.include?(true_size_bytes)
      data.gsub! true_size_bytes, fake_size_bytes

      File.binwrite(fake_zip, data)

      Dir.chdir tmp do
        ::Zip::File.open(fake_zip) do |zf|
          a_entry = zf.find_entry(file_name)
          assert_equal fake_size, a_entry.size

          ::Zip.validate_entry_sizes = false
          assert_output('', /.+'a'.+1B.+/) do
            a_entry.extract
          end
          assert_equal true_size, File.size(file_name)
          FileUtils.rm file_name

          ::Zip.validate_entry_sizes = true
          error = assert_raises ::Zip::EntrySizeError do
            a_entry.extract
          end
          assert_equal(
            "Entry 'a' should be 1B, but is larger when inflated.",
            error.message
          )
        end
      end
    end
  end

  def test_extract_incorrect_size_zip64
    # The uncompressed size fields in the zip file cannot be trusted. This makes
    # it harder for callers to validate the sizes of the files they are
    # extracting, which can lead to denial of service. See also
    # https://en.wikipedia.org/wiki/Zip_bomb
    #
    # This version of the test ensures that fraudulent sizes in the ZIP64
    # extensions are caught.
    Dir.mktmpdir do |tmp|
      real_zip = File.join(tmp, 'real.zip')
      fake_zip = File.join(tmp, 'fake.zip')
      file_name = 'a'
      true_size = 500_000
      fake_size = 1

      ::Zip::File.open(real_zip, create: true) do |zf|
        zf.get_output_stream(file_name) do |os|
          os.write 'a' * true_size
        end
      end

      compressed_size = nil
      ::Zip::File.open(real_zip) do |zf|
        a_entry = zf.find_entry(file_name)
        compressed_size = a_entry.compressed_size
        assert_equal true_size, a_entry.size
      end

      true_size_bytes = [0x1, 16, true_size, compressed_size].pack('vvQ<Q<')
      fake_size_bytes = [0x1, 16, fake_size, compressed_size].pack('vvQ<Q<')

      data = File.binread(real_zip)
      assert data.include?(true_size_bytes)
      data.gsub! true_size_bytes, fake_size_bytes

      File.binwrite(fake_zip, data)

      Dir.chdir tmp do
        ::Zip::File.open(fake_zip) do |zf|
          a_entry = zf.find_entry(file_name)
          assert_equal fake_size, a_entry.size

          ::Zip.validate_entry_sizes = false
          assert_output('', /.+'a'.+1B.+/) do
            a_entry.extract
          end
          assert_equal true_size, File.size(file_name)
          FileUtils.rm file_name

          ::Zip.validate_entry_sizes = true
          error = assert_raises ::Zip::EntrySizeError do
            a_entry.extract
          end
          assert_equal(
            "Entry 'a' should be 1B, but is larger when inflated.",
            error.message
          )
        end
      end
    end
  end

  # Creating the directories for a very long path can use a lot of memory, so
  # it must be refused before any of them are created.
  def test_extract_directory_with_a_path_that_is_too_long
    assert_extract_path_too_long('a/' * 2049)
  end

  def test_extract_path_that_is_too_long_and_leaves_the_destination
    assert_extract_path_too_long(('a/' * 820) + ('../' * 821))
  end

  def test_extract_path_length_limit
    entry = ::Zip::Entry.new('test.zip', 'a')

    assert(entry.safe_extract_path('.', 'a' * 4096).end_with?("/#{'a' * 4096}"))
    assert_raises(::Errno::ENAMETOOLONG) { entry.safe_extract_path('.', 'a' * 4097) }

    # The limit is in bytes, not characters.
    assert_raises(::Errno::ENAMETOOLONG) { entry.safe_extract_path('.', "\u00e9" * 2049) }
  end

  # The limit applies to the path being written, not to the entry's name.
  def test_extract_entry_with_a_long_name_to_a_short_path
    name = "#{'a/' * 2049}file.txt"

    Dir.mktmpdir do |dir|
      ::Zip::File.open_buffer(zip_with_entry(name, 'hello')) do |zf|
        assert_equal('hello', zf.read(name))
        zf.extract(name, 'short.txt', destination_directory: dir)
      end

      assert_equal('hello', ::File.read(::File.join(dir, 'short.txt')))
    end
  end

  def test_extract_added_file_before_saving
    Dir.mktmpdir do |dir|
      # More than is read at once, and nothing at all.
      { 'big.bin' => 'rubyzip' * 10_000, 'empty.txt' => '' }.each do |name, content|
        src = ::File.join(dir, "src-#{name}")
        ::File.binwrite(src, content)

        ::Zip::File.open_buffer(zip_with_entry('first.txt', 'first')) do |zf|
          zf.add(name, src)
          zf.extract(name, destination_directory: dir)
        end

        assert_equal(content, ::File.binread(::File.join(dir, name)))
      end
    end
  end

  def test_extract_added_file_that_has_changed_before_saving
    Dir.mktmpdir do |dir|
      src = ::File.join(dir, 'src.txt')
      ::File.write(src, 'old')

      ::Zip::File.open_buffer(create: true) do |zf|
        zf.add('new.txt', src)
        ::File.write(src, 'new content')
        zf.extract('new.txt', destination_directory: dir)
      end

      assert_equal('new content', ::File.read(::File.join(dir, 'new.txt')))
    end
  end

  def test_extract_added_file_over_itself_before_saving
    Dir.mktmpdir do |dir|
      src = ::File.join(dir, 'src.txt')
      ::File.write(src, 'content')

      ::Zip::File.open_buffer(create: true) do |zf|
        zf.add('src.txt', src)
        zf.extract('src.txt', destination_directory: dir) { true }
      end

      assert_equal('content', ::File.read(src))
    end
  end

  def test_extract_written_entry_before_saving
    [::Zip::Entry::DEFLATED, ::Zip::Entry::STORED].each do |compression_method|
      Dir.mktmpdir do |dir|
        ::Zip::File.open_buffer(zip_with_entry('first.txt', 'first')) do |zf|
          ['first.txt', 'new.txt'].each do |name|
            zf.get_output_stream(name, compression_method: compression_method) do |os|
              os.write("new #{name}")
            end

            zf.extract(name, destination_directory: dir)
            assert_equal("new #{name}", ::File.read(::File.join(dir, name)))

            # The entry must still be usable after it has been extracted.
            assert_equal("new #{name}", zf.read(name))
          end

          saved = ::Zip::File.open_buffer(zf.write_buffer)
          assert_equal('new first.txt', saved.read('first.txt'))
          assert_equal('new new.txt', saved.read('new.txt'))
        end
      end
    end
  end

  # An added file can be written to before it is saved. Its new contents are
  # the ones to extract, not those of the file that was added.
  def test_extract_added_file_that_is_written_to_before_saving
    Dir.mktmpdir do |dir|
      src = ::File.join(dir, 'src.txt')
      ::File.write(src, 'added')

      ::Zip::File.open_buffer(create: true) do |zf|
        zf.add('new.txt', src)
        zf.get_output_stream(zf.get_entry('new.txt')) { |os| os.write('written') }
        zf.extract('new.txt', destination_directory: dir)
      end

      assert_equal('written', ::File.read(::File.join(dir, 'new.txt')))
      assert_equal('added', ::File.read(src))
    end
  end

  def test_extract_entry_that_is_open_for_writing
    Dir.mktmpdir do |dir|
      zf = ::Zip::File.open_buffer(create: true)
      os = zf.get_output_stream('new.txt')
      os.write('half')

      assert_raises(StandardError) { zf.extract('new.txt', destination_directory: dir) }
      refute(::File.exist?(::File.join(dir, 'new.txt')))

      os.close
      zf.extract('new.txt', destination_directory: dir)
      assert_equal('half', ::File.read(::File.join(dir, 'new.txt')))
    end
  end

  private

  def zip_with_entry(name, content = nil)
    ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry(name)
      zos << content if content
    end
  end

  def assert_extract_path_too_long(name)
    Dir.mktmpdir do |dir|
      ::Zip::File.open_buffer(zip_with_entry(name)) do |zf|
        assert_raises(::Errno::ENAMETOOLONG) do
          zf.extract(name, destination_directory: dir)
        end
      end

      assert_empty(Dir.children(dir))
    end
  end
end
