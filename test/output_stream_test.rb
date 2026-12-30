# frozen_string_literal: true

require_relative 'test_helper'
require_relative 'helpers/assert_entry'

class ZipOutputStreamTest < Minitest::Test
  include AssertEntry

  TEST_ZIP = TestZipFile::TEST_ZIP2.clone
  TEST_ZIP.zip_name = 'test/data/generated/output.zip'

  def teardown
    ::Zip.reset!
  end

  def test_new
    zos = ::Zip::OutputStream.new(TEST_ZIP.zip_name)

    assert_equal(Encoding::ASCII_8BIT, zos.external_encoding)
    assert_nil(zos.internal_encoding)

    zos.comment = TEST_ZIP.comment
    write_test_zip(zos)
    zos.close
    assert_test_zip_contents(TEST_ZIP)
  end

  def test_open
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      assert_equal(Encoding::ASCII_8BIT, zos.external_encoding)
      assert_nil(zos.internal_encoding)

      zos.comment = TEST_ZIP.comment
      write_test_zip(zos)
    end
    assert_test_zip_contents(TEST_ZIP)
  end

  def test_open_without_block_forwards_options
    encrypter = ::Zip::TraditionalEncrypter.new('password')
    zos = ::Zip::OutputStream.open(
      TEST_ZIP.zip_name,
      encrypter:             encrypter,
      suppress_extra_fields: true
    )

    assert_same encrypter, zos.instance_variable_get(:@encrypter)
    assert_equal true, zos.instance_variable_get(:@suppress_extra_fields)
  ensure
    zos&.close
  end

  def test_write_buffer
    buffer = ::Zip::OutputStream.write_buffer(::StringIO.new) do |zos|
      assert_equal(Encoding::ASCII_8BIT, zos.external_encoding)
      assert_nil(zos.internal_encoding)

      zos.comment = TEST_ZIP.comment
      write_test_zip(zos)
    end
    File.binwrite(TEST_ZIP.zip_name, buffer.string)
    assert_test_zip_contents(TEST_ZIP)
  end

  def test_write_buffer_binmode
    buffer = ::Zip::OutputStream.write_buffer(::StringIO.new) do |zos|
      assert_equal(Encoding::ASCII_8BIT, zos.external_encoding)
      assert_nil(zos.internal_encoding)

      zos.comment = TEST_ZIP.comment
      write_test_zip(zos)
    end
    assert_equal Encoding::ASCII_8BIT, buffer.external_encoding
  end

  def test_write_buffer_with_temp_file
    tmp_file = Tempfile.new('')

    ::Zip::OutputStream.write_buffer(tmp_file) do |zos|
      zos.comment = TEST_ZIP.comment
      write_test_zip(zos)
    end

    tmp_file.rewind
    File.binwrite(TEST_ZIP.zip_name, tmp_file.read)
    tmp_file.unlink

    assert_test_zip_contents(TEST_ZIP)
  end

  def test_write_buffer_with_temp_file2
    tmp_file = ::File.join(Dir.tmpdir, 'zos.zip')
    ::File.open(tmp_file, 'wb') do |f|
      ::Zip::OutputStream.write_buffer(f) do |zos|
        zos.comment = TEST_ZIP.comment
        write_test_zip(zos)
      end
    end

    ::Zip::File.open(tmp_file) # Should open without error.
  ensure
    ::File.unlink(tmp_file)
  end

  def test_write_buffer_with_default_io
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.comment = TEST_ZIP.comment
      write_test_zip(zos)
    end
    File.binwrite(TEST_ZIP.zip_name, buffer.string)
    assert_test_zip_contents(TEST_ZIP)
  end

  def test_writing_to_closed_stream
    assert_i_o_error_in_closed_stream { |zos| zos << 'hello world' }
    assert_i_o_error_in_closed_stream { |zos| zos.puts 'hello world' }
    assert_i_o_error_in_closed_stream { |zos| zos.write 'hello world' }
  end

  def test_cannot_open_file
    name = TestFiles::EMPTY_TEST_DIR
    begin
      ::Zip::OutputStream.open(name)
    rescue SystemCallError
      assert($ERROR_INFO.kind_of?(Errno::EISDIR) || # Linux
                 $ERROR_INFO.kind_of?(Errno::EEXIST) || # Windows/cygwin
                 $ERROR_INFO.kind_of?(Errno::EACCES), # Windows
             "Expected Errno::EISDIR (or on win/cygwin: Errno::EEXIST), but was: #{$ERROR_INFO.class}")
    end
  end

  def test_put_next_entry
    stored_text = 'hello world in stored text'
    entry_name = 'file1'
    comment = 'my comment'
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry(entry_name, comment, nil, ::Zip::Entry::STORED)
      zos << stored_text
    end

    assert(File.read(TEST_ZIP.zip_name, mode: 'rb')[stored_text])
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(stored_text, zf.read(entry_name))
    end
  end

  def test_put_next_entry_using_zip_entry_creates_entries_with_correct_timestamps
    file = ::File.open('test/data/file2.txt', 'rb')
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zip_entry = ::Zip::Entry.new(
        zos, file.path, time: ::Zip::DOSTime.at(file.mtime)
      )
      zos.put_next_entry(zip_entry)
      zos << file.read
    end

    ::Zip::InputStream.open(TEST_ZIP.zip_name) do |io|
      while (entry = io.get_next_entry)
        # Compare DOS Times, since they are stored with two seconds accuracy
        assert(::Zip::DOSTime.at(file.mtime) == ::Zip::DOSTime.at(entry.mtime))
      end
    end
  end

  def test_put_next_entry_skips_invalid_extra_fields
    assert_output('', /\AWARNING: skipping invalid 'universaltime' [^\n]*'bad_ut.txt'\.\n\z/) do
      write_entry_with_invalid_extra_field
    end
    assert_invalid_extra_field_skipped
  end

  def test_put_next_entry_skips_invalid_extra_fields_silently
    Zip.warn_invalid_extra_fields = false

    assert_silent { write_entry_with_invalid_extra_field }
    assert_invalid_extra_field_skipped
  end

  def test_put_next_entry_raises_on_duplicate_name
    Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry('dup.txt')
      zos << 'first content'

      error = assert_raises(Zip::EntryExistsError) do
        zos.put_next_entry('dup.txt')
      end
      assert_match(/'put_next_entry'/, error.message)
    end

    # The first entry's data and central directory record remain intact -
    # this is the rubyzip/rubyzip#562 regression.
    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(1, zf.size)
      assert_equal('first content', zf.read('dup.txt'))
    end
  end

  def test_put_next_entry_allows_duplicate_name_when_configured
    Zip.allow_duplicate_entry_names = true

    Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry('dup.txt')
      zos << 'first content'
      zos.put_next_entry('dup.txt')
      zos << 'second content'
    end

    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      matches = zf.find_entry('dup.txt')
      assert_equal(2, matches.size)
      assert_equal(['first content', 'second content'],
                   matches.map { |e| zf.get_input_stream(e, &:read) })
    end
  end

  def test_copy_raw_entry_raises_on_duplicate_name
    entry = Zip::File.open(TestZipFile::TEST_ZIP2.zip_name, &:entries).first

    Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.copy_raw_entry(entry)

      error = assert_raises(Zip::EntryExistsError) do
        zos.copy_raw_entry(entry)
      end
      assert_match(/'copy_raw_entry'/, error.message)
    end

    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(1, zf.size)
    end
  end

  def test_copy_raw_entry_allows_duplicate_name_when_configured
    entry = Zip::File.open(TestZipFile::TEST_ZIP2.zip_name, &:entries).first

    Zip.allow_duplicate_entry_names = true
    Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.copy_raw_entry(entry)
      zos.copy_raw_entry(entry)
    end

    Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(2, zf.find_entry(entry.name).size)
    end
  end

  def test_chained_put_into_next_entry
    stored_text = 'hello world in stored text'
    stored_text2 = 'with chain'
    entry_name = 'file1'
    comment = 'my comment'
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry(entry_name, comment, nil, ::Zip::Entry::STORED)
      zos << stored_text << stored_text2
    end

    assert(File.read(TEST_ZIP.zip_name, mode: 'rb')[stored_text])
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      assert_equal(stored_text + stored_text2, zf.read(entry_name))
    end
  end

  def test_print_deflated
    buffer = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('print_test')
      output = zos.print 'hello,', ' world'
      assert_nil(output)
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('print_test', entry.name)
      assert_equal('hello, world', zis.read)
    end
  end

  def test_printf_deflated
    buffer = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('printf_test')
      output = zos.printf('hello, %s', 'world')
      assert_nil(output)
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('printf_test', entry.name)
      assert_equal('hello, world', zis.read)
    end
  end

  def test_write_deflated
    buffer = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('write_test')
      output = zos.write 'hello, world'
      assert_equal(12, output)
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert_equal('hello, world', zis.read)
    end
  end

  def test_zip64_default_usage
    buffer = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('write_test')
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
    end
  end

  def test_zip64_default_usage_file
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry('write_test')
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
    end
  end

  def test_zip64_off_by_default
    Zip.write_zip64_support = false
    buffer = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('write_test')
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
    end
  end

  def test_zip64_off_by_default_file
    Zip.write_zip64_support = false
    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry('write_test')
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
    end
  end

  def test_zip64_and_ut_suppressed
    buffer = Zip::OutputStream.write_buffer(suppress_extra_fields: true) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test')
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
      refute(entry.absolute_time?)
    end
  end

  def test_only_zip64_suppressed
    buffer = Zip::OutputStream.write_buffer(suppress_extra_fields: :zip64) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test')
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
      assert(entry.absolute_time?)
    end
  end

  def test_zip64_and_ut_suppressed_file
    ::Zip::OutputStream.open(TEST_ZIP.zip_name, suppress_extra_fields: true) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test')
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
      refute(entry.absolute_time?)
    end
  end

  def test_only_zip64_suppressed_file
    ::Zip::OutputStream.open(TEST_ZIP.zip_name, suppress_extra_fields: :zip64) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test')
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      refute(entry.zip64?)
      assert(entry.absolute_time?)
    end
  end

  def test_ut_but_not_zip64_suppressed_with_large_size
    buffer = ::Zip::OutputStream.write_buffer(suppress_extra_fields: true) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test', size: 0x1_0000_0000)
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
      refute(entry.absolute_time?)
    end
  end

  def test_only_zip64_not_ut_suppressed_with_large_size
    buffer = ::Zip::OutputStream.write_buffer(suppress_extra_fields: :zip64) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test', size: 0x1_0000_0000)
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(buffer) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
      assert(entry.absolute_time?)
    end
  end

  def test_ut_but_not_zip64_suppressed_with_large_size_file
    ::Zip::OutputStream.open(TEST_ZIP.zip_name, suppress_extra_fields: true) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test', size: 0x1_0000_0000)
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
      refute(entry.absolute_time?)
    end
  end

  def test_only_zip64_not_ut_suppressed_with_large_size_file
    ::Zip::OutputStream.open(TEST_ZIP.zip_name, suppress_extra_fields: :zip64) do |zos|
      entry = ::Zip::Entry.new(nil, 'write_test', size: 0x1_0000_0000)
      entry.atime = Time.now
      zos.put_next_entry(entry)
      zos.write 'hello, world!'
    end

    Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      assert_equal('write_test', entry.name)
      assert(entry.zip64?)
      assert(entry.absolute_time?)
    end
  end

  def test_write_nil_and_non_strings
    [::Zip::Entry::DEFLATED, ::Zip::Entry::STORED].each do |method|
      buffer = ::Zip::OutputStream.write_buffer do |zos|
        zos.put_next_entry('test.txt', nil, nil, method)
        assert_equal(4, zos.write('one '))
        assert_equal(0, zos.write(nil))
        assert_equal(2, zos.write(42))
        zos << nil << :' two'
      end

      ::Zip::File.open_buffer(buffer) do |zf|
        assert_equal('one 42 two', zf.read('test.txt'))
      end
    end
  end

  def test_put_next_entry_clears_data_descriptor_flag
    entry = ::Zip::File.open('test/data/gpbit3stored.zip') { |zf| zf.get_entry('file1.txt') }
    refute_equal(0, entry.gp_flags & 0b1000)

    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry(entry)
      zos.write('new content')
    end

    ::Zip::File.open_buffer(buffer) do |zf|
      assert_equal(0, zf.get_entry('file1.txt').gp_flags & 0b1000)
      assert_equal('new content', zf.read('file1.txt'))
    end
  end

  # The flag stays set with traditional encryption, so there has to be a descriptor.
  def test_copy_raw_entry_writes_data_descriptor_with_traditional_encryption
    encrypter = ::Zip::TraditionalEncrypter.new('password')
    decrypter = ::Zip::TraditionalDecrypter.new('password')

    # The sizes take 8 bytes each if the local header has a Zip64 field.
    { false => 'VVQ<Q<', :zip64 => 'VVVV' }.each do |suppress, format|
      source = ::Zip::OutputStream.write_buffer(
        encrypter: encrypter, suppress_extra_fields: suppress
      ) do |zos|
        zos.put_next_entry('secret.txt')
        zos.write('secret')
      end
      entry = ::Zip::File.open_buffer(source).get_entry('secret.txt')

      buffer = ::Zip::OutputStream.write_buffer do |zos|
        zos.copy_raw_entry(entry)
        zos.put_next_entry('new.txt')
        zos.write('new')
      end

      ::Zip::InputStream.open(buffer, decrypter: decrypter) do |zis|
        copied = zis.get_next_entry
        assert_equal(!suppress, copied.zip64?)
        assert_equal('secret', zis.read)

        descriptor = [0x08074b50, copied.crc, copied.compressed_size, copied.size].pack(format)
        assert_equal(descriptor, buffer.string[copied.next_header_offset, descriptor.bytesize])

        assert_equal('new.txt', zis.get_next_entry.name)
        assert_equal('new', zis.read)
      end
    end
  end

  def test_copy_raw_entry_reads_replaced_archive_at_same_path
    Dir.mktmpdir do |tmp|
      src = ::File.join(tmp, 'src.zip')
      out = ::File.join(tmp, 'out.zip')

      ::Zip::OutputStream.open(out) do |zos|
        ::Zip::File.open(src, create: true) do |zf|
          zf.get_output_stream('first.txt') { |f| f.write('first payload') }
        end
        ::Zip::File.open(src) { |zf| zos.copy_raw_entry(zf.find_entry('first.txt')) }

        ::File.delete(src)
        ::Zip::File.open(src, create: true) do |zf|
          zf.get_output_stream('second.txt') { |f| f.write('second payload') }
        end
        ::Zip::File.open(src) { |zf| zos.copy_raw_entry(zf.find_entry('second.txt')) }
      end

      ::Zip::File.open(out) do |zf|
        assert_equal('first payload', zf.read('first.txt'))
        assert_equal('second payload', zf.read('second.txt'))
      end
    end
  end

  def test_with_raw_source_closes_handle_on_exception
    Dir.mktmpdir do |tmp|
      src = ::File.join(tmp, 'src.zip')
      out = ::File.join(tmp, 'out.zip')
      ::Zip::File.open(src, create: true) do |zf|
        zf.get_output_stream('a.txt') { |f| f.write('hello') }
      end

      opened_io = nil
      assert_raises(RuntimeError) do
        ::Zip::OutputStream.open(out) do |zos|
          zos.with_raw_source(src) do
            ::Zip::File.open(src) { |zf| zos.copy_raw_entry(zf.find_entry('a.txt')) }
            opened_io = zos.instance_variable_get(:@raw_source_io)
            refute(opened_io.closed?)
            raise 'boom'
          end
        end
      end

      assert(opened_io.closed?)
    end
  end

  def assert_i_o_error_in_closed_stream
    assert_raises(IOError) do
      zos = ::Zip::OutputStream.new('test/data/generated/test_putOnClosedStream.zip')
      zos.close
      yield zos
    end
  end

  def write_test_zip(zos)
    TEST_ZIP.entry_names.each do |entry_name|
      zos.put_next_entry(entry_name)
      File.open(entry_name, 'rb') { |f| zos.write(f.read) }
    end
  end

  # The UT field claims an mtime, but doesn't have one, so it is invalid.
  def write_entry_with_invalid_extra_field
    extra = "UT\x01\x00\x01Ux\x04\x00\xE8\x03\xE8\x03".b
    entry = ::Zip::Entry.new(TEST_ZIP.zip_name, 'bad_ut.txt', extra: extra)

    ::Zip::OutputStream.open(TEST_ZIP.zip_name) do |zos|
      zos.put_next_entry(entry)
      zos << 'hello'
    end
  end

  def assert_invalid_extra_field_skipped
    ::Zip::File.open(TEST_ZIP.zip_name) do |zf|
      entry = zf.get_entry('bad_ut.txt')
      refute(entry.extra.member?(:universaltime))
      assert(entry.extra.member?(:iunix))
      assert_equal('hello', zf.read(entry))
    end

    ::Zip::InputStream.open(TEST_ZIP.zip_name) do |zis|
      entry = zis.get_next_entry
      refute(entry.extra.member?(:universaltime))
      assert_equal(1_000, entry.extra[:iunix].uid)
      assert_equal('hello', zis.read)
    end
  end
end
