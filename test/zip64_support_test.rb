# frozen_string_literal: true

require_relative 'test_helper'

class Zip64SupportTest < Minitest::Test
  TEST_FILE = File.join(File.dirname(__FILE__), 'data', 'zip64-sample.zip')
  SYMLINK_ZIP = File.join(File.dirname(__FILE__), 'data', 'path_traversal', 'jwilk', 'dirsymlink.zip')

  def test_open_zip64_file
    zip_file = ::Zip::File.open(TEST_FILE)
    assert(!zip_file.nil?)
    assert(zip_file.entries.count == 2)
    test_rb = zip_file.entries.find { |x| x.name == 'test.rb' }
    assert(test_rb.size == 482)
    assert(test_rb.compressed_size == 229)
  end

  # A size or offset of 0xFFFFFFFF in a header means that its real value is
  # in the Zip64 extra field, so an entry is rejected if that is missing.
  def test_zip64_field_missing_cdir_compressed_size_is_rejected
    zip = zip64_zip
    shrink_zip64_field(zip, cdir_offset(zip), local: false)

    assert_zip64_entry_rejected('compressed size') { Zip::File.open_buffer(zip) }
  end

  def test_zip64_field_missing_cdir_local_header_offset_is_rejected
    zip = zip64_zip
    zip[cdir_offset(zip) + 42, 4] = [0xFFFFFFFF].pack('V')

    assert_zip64_entry_rejected('local header offset') { Zip::File.open_buffer(zip) }
  end

  def test_zip64_field_missing_local_compressed_size_is_rejected
    zip = zip64_zip
    shrink_zip64_field(zip, 0, local: true)

    assert_zip64_entry_rejected('compressed size') do
      Zip::InputStream.open(StringIO.new(zip), &:get_next_entry)
    end
  end

  # With Zip64 write support off, a Zip64 field that is already there must
  # still be filled in, so that the local header's size markers have data.
  def test_existing_zip64_field_filled_with_write_support_off
    zip = zip64_zip
    compressed_size = Zip::File.open_buffer(zip).entries.first.compressed_size

    # Leave only the uncompressed size in the central directory Zip64 field.
    offset = cdir_offset(zip)
    shrink_zip64_field(zip, offset, local: false)
    zip[offset + 20, 4] = [compressed_size].pack('V')

    Zip.write_zip64_support = false
    zf = Zip::File.open_buffer(zip)
    zf.get_output_stream('b.txt') { |os| os << 'world' }
    out = zf.write_buffer(StringIO.new).string

    Zip::InputStream.open(StringIO.new(out)) do |zis|
      %w[a.txt hello b.txt world].each_slice(2) do |name, content|
        entry = zis.get_next_entry
        assert_equal(name, entry.name)
        assert_equal(content.bytesize, entry.size)
        assert_equal(content, zis.read)
      end
      assert_nil(zis.get_next_entry)
    end

    Zip::File.open_buffer(out) do |zip_file|
      assert_equal('hello', zip_file.read('a.txt'))
      assert_equal('world', zip_file.read('b.txt'))
    end
  ensure
    Zip.reset!
  end

  def test_local_zip64_field_with_one_size_filled_with_write_support_off
    [:original_size, :compressed_size].each do |size|
      Zip.write_zip64_support = false
      entry = Zip::Entry.new('f.zip', 'a.txt', size: 5, compressed_size: 5, crc: 1)
      entry.extra.create(:zip64).send(:"#{size}=", 5)

      io = StringIO.new(+'')
      entry.write_local_entry(io)
      io << 'hello'
      io.rewind

      read = Zip::Entry.read_local_entry(io)
      assert_equal(5, read.size)
      assert_equal(5, read.compressed_size)
      assert_equal(5, read.extra[:zip64].original_size)
      assert_equal(5, read.extra[:zip64].compressed_size)
    end
  ensure
    Zip.reset!
  end

  # Directories and symlinks that already have a Zip64 field must have it
  # filled in too, so that the local header's size markers have data.
  def test_non_file_zip64_field_with_one_size_is_filled
    types = [:directory, :symlink]
    sizes = [:original_size, :compressed_size]
    [true, false].each do |support|
      types.each do |type|
        sizes.each do |size|
          Zip.write_zip64_support = support
          entry = non_file_entry(type)
          assert_equal(type, entry.ftype)
          entry.extra.create(:zip64).send(:"#{size}=", entry.send(size == :original_size ? :size : :compressed_size))

          io = StringIO.new(+'')
          entry.write_local_entry(io)
          io.rewind

          read = Zip::Entry.read_local_entry(io)
          assert_equal(entry.size, read.size)
          assert_equal(entry.compressed_size, read.compressed_size)
          assert_equal(entry.size, read.extra[:zip64].original_size)
          assert_equal(entry.compressed_size, read.extra[:zip64].compressed_size)
        end
      end
    end
  ensure
    Zip.reset!
  end

  def test_read_zip64_cdir_offset
    Zip::File.open_buffer(zip64_cdir_offset_zip) do |zip_file|
      assert_equal(60, zip_file.find_entry('b.txt').extra[:zip64].relative_header_offset)
      assert_equal('hello', zip_file.read('a.txt'))
      assert_equal('world', zip_file.read('b.txt'))
    end
  end

  # An entry that moves must not keep the offset its Zip64 field was read with.
  def test_moved_entry_zip64_offset_is_refreshed
    [true, false].each do |support|
      Zip.write_zip64_support = support
      zf = Zip::File.open_buffer(zip64_cdir_offset_zip)
      zf.remove('a.txt')
      out = zf.write_buffer(StringIO.new).string

      Zip::File.open_buffer(out) do |zip_file|
        entry = zip_file.find_entry('b.txt')
        assert_equal(0, entry.local_header_offset)
        assert_nil(entry.extra[:zip64].relative_header_offset)
        assert_equal('world', zip_file.read(entry))
      end

      Zip::InputStream.open(StringIO.new(out)) do |zis|
        assert_equal('b.txt', zis.get_next_entry.name)
        assert_equal('world', zis.read)
      end
    end
  ensure
    Zip.reset!
  end

  def test_stale_zip64_offset_and_disk_number_are_refreshed
    offsets = [100, 0x1_0000_0010]
    [true, false].each do |support|
      offsets.each do |offset|
        Zip.write_zip64_support = support
        entry = Zip::Entry.new('f.zip', 'a.txt', size: 5, compressed_size: 5, crc: 1)
        zip64 = entry.extra.create(:zip64)
        zip64.relative_header_offset = 0x1_0000_0000
        zip64.disk_start_number = 3
        entry.local_header_offset = offset

        io = StringIO.new(+'')
        entry.write_c_dir_entry(io)
        io.rewind

        read = Zip::Entry.read_c_dir_entry(io)
        assert_equal(offset, read.local_header_offset)
        if offset < 0xFFFFFFFF
          assert_nil(read.extra[:zip64].relative_header_offset)
        else
          assert_equal(offset, read.extra[:zip64].relative_header_offset)
        end
        assert_nil(read.extra[:zip64].disk_start_number)
      end
    end
  ensure
    Zip.reset!
  end

  private

  def non_file_entry(type)
    return Zip::Entry.new('f.zip', 'd/') if type == :directory

    Zip::File.open(SYMLINK_ZIP) { |zf| zf.find_entry('tmp') }
  end

  # Write a zip with two small entries, and then move the second entry's
  # local header offset into its central directory Zip64 extra field, as
  # if the archive was over 4GiB.
  def zip64_cdir_offset_zip
    Zip.write_zip64_support = true
    zip = Zip::OutputStream.write_buffer(StringIO.new) do |zos|
      zos.put_next_entry('a.txt', '', nil, Zip::Entry::STORED)
      zos << 'hello'
      zos.put_next_entry('b.txt', '', nil, Zip::Entry::STORED)
      zos << 'world'
    end.string

    entry = zip.index([Zip::CENTRAL_DIRECTORY_ENTRY_SIGNATURE].pack('V'), cdir_offset(zip) + 4)
    offset = zip[entry + 42, 4].unpack1('V')
    zip[entry + 42, 4] = [0xFFFFFFFF].pack('V')

    # Grow the Zip64 field to hold the offset after the two sizes.
    name_length, extra_length = zip[entry + 28, 4].unpack('vv')
    extra = entry + 46 + name_length
    assert_equal("\x01\x00\x10\x00".b, zip[extra, 4])
    zip[extra + 2, 2] = [24].pack('v')
    zip.insert(extra + 20, [offset].pack('Q<'))
    zip[entry + 30, 2] = [extra_length + 8].pack('v')

    # The central directory is now 8 bytes bigger.
    eocd = zip.rindex([Zip::CentralDirectory::END_OF_CD_SIG].pack('V'))
    zip[eocd + 12, 4] = [zip[eocd + 12, 4].unpack1('V') + 8].pack('V')
    zip
  ensure
    Zip.reset!
  end

  def assert_zip64_entry_rejected(missing, &block)
    error = assert_raises(Zip::InvalidEntryError, &block)
    assert_equal('a.txt', error.entry_name)
    assert_equal("Entry 'a.txt' cannot be read: Zip64 extra field is missing the #{missing}.", error.message)
  end

  # Write a zip with a single small entry, which has a Zip64 extra field
  # holding both of its sizes in both its local and central directory headers.
  def zip64_zip
    Zip.write_zip64_support = true
    Zip::OutputStream.write_buffer(StringIO.new) do |zos|
      zos.put_next_entry('a.txt')
      zos << 'hello'
    end.string
  ensure
    Zip.reset!
  end

  def cdir_offset(zip)
    zip.index([Zip::CENTRAL_DIRECTORY_ENTRY_SIGNATURE].pack('V'))
  end

  # Shrink the Zip64 extra field of the header at `offset` so that it only
  # holds the uncompressed size; the rest of its data becomes an unknown field.
  def shrink_zip64_field(zip, offset, local:)
    name_length_at, header_length = local ? [26, 30] : [28, 46]
    extra = offset + header_length + zip[offset + name_length_at, 2].unpack1('v')
    assert_equal("\x01\x00\x10\x00".b, zip[extra, 4])

    zip[extra + 2, 2] = [8].pack('v')
  end
end
