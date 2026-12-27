# frozen_string_literal: true

require 'timeout'

require_relative 'test_helper'

class ReadEntrySizeTest < Minitest::Test
  ENTRY_NAME = 'zeros.bin'
  REAL_SIZE = 256 * 1024
  CLAIMED_SIZE = 10

  def teardown
    Zip.reset!
  end

  def test_file_read_raises_on_understated_size
    Zip.validate_entry_sizes = true

    Zip::File.open_buffer(StringIO.new(understated_zip)) do |zf|
      entry = zf.find_entry(ENTRY_NAME)
      assert_equal CLAIMED_SIZE, entry.size

      assert_raises(Zip::EntrySizeError) { zf.read(entry) }
      assert_raises(Zip::EntrySizeError) { entry.get_input_stream(&:read) }
    end
  end

  def test_file_read_raises_when_only_central_size_is_understated
    Zip.validate_entry_sizes = true

    buf = deflated_zip.dup
    cdir = buf.index("PK\x01\x02".b)
    buf[cdir + 24, 4] = [CLAIMED_SIZE].pack('V')

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_equal CLAIMED_SIZE, zf.find_entry(ENTRY_NAME).size
      assert_raises(Zip::EntrySizeError) { zf.read(ENTRY_NAME) }
    end
  end

  def test_stream_read_raises_on_understated_size
    Zip.validate_entry_sizes = true

    Zip::InputStream.open(StringIO.new(understated_zip)) do |is|
      is.get_next_entry
      assert_raises(Zip::EntrySizeError) { is.read }
    end
  end

  def test_chunked_read_raises_on_understated_size
    Zip.validate_entry_sizes = true

    Zip::File.open_buffer(StringIO.new(understated_zip)) do |zf|
      assert_raises(Zip::EntrySizeError) do
        zf.find_entry(ENTRY_NAME).get_input_stream do |is|
          nil while is.read(1024)
        end
      end
    end
  end

  def test_read_is_unchecked_when_validation_disabled
    Zip.validate_entry_sizes = false

    Zip::File.open_buffer(StringIO.new(understated_zip)) do |zf|
      assert_equal REAL_SIZE, zf.read(ENTRY_NAME).bytesize
    end
  end

  def test_honest_sizes_read_normally
    Zip.validate_entry_sizes = true
    buf = deflated_zip

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_equal "\0".b * REAL_SIZE, zf.read(ENTRY_NAME).b
    end
    Zip::InputStream.open(StringIO.new(buf)) do |is|
      is.get_next_entry
      assert_equal REAL_SIZE, is.read.bytesize
    end
  end

  # The local header's bit 3 (sizes are in a data descriptor) and a zero CRC
  # must not turn the check off if the header declares a size anyway.
  def test_stream_read_raises_on_understated_size_with_data_descriptor_flag
    Zip.validate_entry_sizes = true

    buf = understated_zip
    buf[6, 2] = [buf[6, 2].unpack1('v') | 8].pack('v')
    buf[14, 4] = [0].pack('V')

    Zip::InputStream.open(StringIO.new(buf)) do |is|
      assert_equal CLAIMED_SIZE, is.get_next_entry.size
      assert_raises(Zip::EntrySizeError) { is.read }
    end
  end

  # However much is asked for, stop inflating soon after the declared size.
  def test_oversized_entry_is_not_fully_inflated
    Zip.validate_entry_sizes = true
    Zip.inflater_chunk_size = 16

    [[:read, nil], [:read, 1 << 30], [:sysread, nil], [:sysread, 1 << 30]].each do |method, maxlen|
      Zip::InputStream.open(StringIO.new(understated_zip)) do |is|
        is.get_next_entry
        assert_raises(Zip::EntrySizeError) { is.send(method, maxlen) }

        inflater = is.instance_variable_get(:@decompressor).instance_variable_get(:@zlib_inflater)
        assert_operator inflater.total_out, :<, REAL_SIZE / 2, "#{method}(#{maxlen.inspect})"
      end
    end
  end

  # The local header can claim any size at all, whatever the central directory
  # says, so running out of stored data must end the read. The data is read
  # no further than its compressed size, so the read ends by raising.
  def test_read_stored_entry_with_huge_local_size_terminates
    Zip.validate_entry_sizes = true

    buf = zip64_zip('hello', Zip::Entry::STORED, local_size: 1 << 62, central_size: 1 << 20)
    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      Timeout.timeout(5) do
        error = assert_raises(Zip::Error) { zf.read(ENTRY_NAME) }
        assert_equal('Truncated stored entry data', error.message)
      end
    end
  end

  def test_read_deflated_entry_with_huge_declared_size
    Zip.validate_entry_sizes = true

    size = (2**64) - 1
    deflated = Zlib::Deflate.new(nil, -Zlib::MAX_WBITS).deflate('hello', Zlib::FINISH)
    buf = zip64_zip(deflated, Zip::Entry::DEFLATED, local_size: size, central_size: size,
                                                    crc: Zlib.crc32('hello'))
    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_equal size, zf.find_entry(ENTRY_NAME).size
      assert_equal 'hello', zf.read(ENTRY_NAME)
    end
  end

  def test_next_entry_is_checked_against_its_own_size
    Zip.validate_entry_sizes = true

    buf = Zip::OutputStream.write_buffer(StringIO.new) do |os|
      os.put_next_entry('small')
      os.write('a')
      os.put_next_entry('large')
      os.write('b' * 1000)
    end.string

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      zf.find_entry('small').get_input_stream do |is|
        assert_equal 'a', is.read
        assert_equal 'large', is.get_next_entry.name
        assert_equal 'b' * 1000, is.read
      end
    end
  end

  def test_rewind_resets_size_check
    Zip.validate_entry_sizes = true

    Zip::File.open_buffer(StringIO.new(deflated_zip)) do |zf|
      zf.find_entry(ENTRY_NAME).get_input_stream do |is|
        2.times do
          assert_equal REAL_SIZE, is.read.bytesize
          is.rewind
        end
      end
    end
  end

  private

  def deflated_zip
    Zip::OutputStream.write_buffer(StringIO.new) do |os|
      os.put_next_entry(ENTRY_NAME)
      os.write("\0".b * REAL_SIZE)
    end.string
  end

  def understated_zip
    buf = deflated_zip.dup
    buf[22, 4] = [CLAIMED_SIZE].pack('V')
    cdir = buf.index("PK\x01\x02".b)
    buf[cdir + 24, 4] = [CLAIMED_SIZE].pack('V')
    buf
  end

  # Hand-build a single entry archive with its sizes in zip64 extra fields.
  def zip64_zip(data, method, local_size:, central_size:, crc: 0)
    data = data.b
    local_extra, central_extra = [local_size, central_size].map do |size|
      [1, 16, size, data.bytesize].pack('vvQ<Q<')
    end
    common = [0, method, 0, 33, crc, 0xFFFFFFFF, 0xFFFFFFFF, ENTRY_NAME.bytesize, 20]

    local = ["PK\x03\x04", 45, *common].pack('a4vvvvvVVVvv') + ENTRY_NAME + local_extra + data
    cdir = ["PK\x01\x02", 45, 45, *common, 0, 0, 0, 0, 0].pack('a4vvvvvvVVVvvvvvVV') +
           ENTRY_NAME + central_extra
    eocd = ["PK\x05\x06", 0, 0, 1, 1, cdir.bytesize, local.bytesize, 0].pack('a4vvvvVVv')
    local + cdir + eocd
  end
end
