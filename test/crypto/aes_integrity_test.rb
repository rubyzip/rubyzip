# frozen_string_literal: true

require_relative '../test_helper'

# Tests that the AES authentication code is always verified when an AES
# encrypted entry is read to the end, regardless of what the (unauthenticated)
# size fields in the local and central headers claim.
class AESIntegrityTest < Minitest::Test
  PASSWORD = 'password'
  STRENGTH = ::Zip::AESEncryption::STRENGTH_256_BIT
  HEADER_SIZE = 18 # 16-byte salt + 2-byte password verifier.
  MAC_SIZE = ::Zip::AESEncryption::AUTHENTICATION_CODE_LENGTH
  ENTRY_NAME = 'a.txt'

  SMALL_DATA = "SECRET-#{'X' * 80}".freeze
  LARGE_DATA = Random.new(1).bytes(100_000)
  RANDOM_DATA = Random.new(2).bytes(2_000) # Deflates into literal bytes.

  def setup
    @zip64 = ::Zip.write_zip64_support
    ::Zip.write_zip64_support = false
  end

  def teardown
    ::Zip.write_zip64_support = @zip64
  end

  # Controls: untouched archives must still read correctly.

  def test_untouched_entries_read_correctly
    [SMALL_DATA, LARGE_DATA, ''].each do |data|
      [::Zip::COMPRESSION_METHOD_STORE, ::Zip::COMPRESSION_METHOD_DEFLATE].each do |method|
        buf = aes_zip(data, method)

        assert_equal data.b, stream_read(buf).b
        assert_equal data.b, file_read(buf).b
        assert_equal data.b, stream_read_in_pieces(buf, 7).b
      end
    end
  end

  def test_existing_aes_fixtures_read_correctly
    %w[zip-aes-128 zip-aes-256].each_with_index do |name, i|
      strength = i.zero? ? ::Zip::AESEncryption::STRENGTH_128_BIT : STRENGTH
      decrypter = ::Zip::AESDecrypter.new(PASSWORD, strength)
      expected = ::File.read("test/data/#{name}.txt")

      ::Zip::InputStream.open("test/data/#{name}.zip", decrypter: decrypter) do |is|
        is.get_next_entry
        assert_equal expected, is.read
      end
    end
  end

  # Tampering: every case must raise rather than return data.

  def test_flip_without_size_change_raises
    buf = flip(aes_zip(SMALL_DATA, ::Zip::COMPRESSION_METHOD_STORE), 2)

    assert_integrity_failure(buf)
  end

  def test_stored_flip_with_enlarged_compressed_size_raises
    buf = pad(flip(aes_zip(SMALL_DATA, ::Zip::COMPRESSION_METHOD_STORE), 2), 70_000)

    assert_integrity_failure(buf)
  end

  def test_stored_enlarged_compressed_size_without_flip_raises
    buf = pad(aes_zip(SMALL_DATA, ::Zip::COMPRESSION_METHOD_STORE), 70_000)

    assert_integrity_failure(buf)
  end

  def test_deflate_flip_with_enlarged_compressed_size_raises
    buf = pad(flip(aes_zip(RANDOM_DATA, ::Zip::COMPRESSION_METHOD_DEFLATE), 100), 70_000)

    assert_integrity_failure(buf)
  end

  def test_stored_flip_with_shrunk_size_raises
    buf = shrink_size(flip(aes_zip(LARGE_DATA, ::Zip::COMPRESSION_METHOD_STORE), 2), 40_000)

    assert_integrity_failure(buf)
  end

  def test_stored_shrunk_size_without_flip_raises
    buf = shrink_size(aes_zip(LARGE_DATA, ::Zip::COMPRESSION_METHOD_STORE), 40_000)

    assert_integrity_failure(buf)
  end

  def test_corrupted_auth_code_raises
    buf = aes_zip(SMALL_DATA, ::Zip::COMPRESSION_METHOD_STORE)
    start, csize = data_region(buf)
    buf.setbyte(start + csize - 1, buf.getbyte(start + csize - 1) ^ 0xff)

    assert_integrity_failure(buf)
  end

  def test_empty_entry_with_corrupted_auth_code_raises
    [::Zip::COMPRESSION_METHOD_STORE, ::Zip::COMPRESSION_METHOD_DEFLATE].each do |method|
      buf = aes_zip('', method)
      start, csize = data_region(buf)
      buf.setbyte(start + csize - 1, buf.getbyte(start + csize - 1) ^ 0xff)

      assert_integrity_failure(buf)
    end
  end

  def test_compressed_size_smaller_than_aes_overhead_raises
    buf = aes_zip(SMALL_DATA, ::Zip::COMPRESSION_METHOD_STORE)
    set_compressed_size(buf, HEADER_SIZE + MAC_SIZE - 1)
    set_size(buf, 0)

    assert_integrity_failure(buf)
  end

  def test_truncated_ciphertext_raises
    buf = aes_zip(LARGE_DATA, ::Zip::COMPRESSION_METHOD_STORE)
    start, = data_region(buf)
    truncated = buf[0, start + HEADER_SIZE + 50_000]

    assert_raises(::Zip::Error) { stream_read(truncated) }
  end

  private

  def aes_zip(data, method)
    encrypter = ::Zip::AESEncrypter.new(PASSWORD, STRENGTH)
    ::Zip::OutputStream.write_buffer(::StringIO.new, encrypter: encrypter) do |os|
      entry = ::Zip::Entry.new('zip', ENTRY_NAME)
      entry.compression_method = method
      os.put_next_entry(entry)
      os.write(data)
    end.string
  end

  def decrypter
    ::Zip::AESDecrypter.new(PASSWORD, STRENGTH)
  end

  def stream_read(buf)
    ::Zip::InputStream.open(::StringIO.new(buf), decrypter: decrypter) do |is|
      is.get_next_entry
      is.read
    end
  end

  def stream_read_in_pieces(buf, size)
    ::Zip::InputStream.open(::StringIO.new(buf), decrypter: decrypter) do |is|
      is.get_next_entry
      out = +''.b
      while (chunk = is.read(size))
        out << chunk
      end
      out
    end
  end

  def file_read(buf)
    out = nil
    ::Zip::File.open_buffer(::StringIO.new(buf)) do |zf|
      out = zf.find_entry(ENTRY_NAME).get_input_stream(decrypter: decrypter, &:read)
    end
    out
  end

  def assert_integrity_failure(buf)
    assert_raises(::Zip::Error) { stream_read(buf) }
    assert_raises(::Zip::Error) { file_read(buf) }
  end

  # Start offset and declared compressed size of the (single) entry's data.
  def data_region(buf)
    name_len, extra_len = buf[26, 4].unpack('vv')
    [30 + name_len + extra_len, buf[18, 4].unpack1('V')]
  end

  def central_header_offset(buf)
    buf.index("PK\x01\x02".b)
  end

  def flip(buf, offset)
    buf = buf.dup
    start, = data_region(buf)
    i = start + HEADER_SIZE + offset
    buf.setbyte(i, buf.getbyte(i) ^ 0xff)
    buf
  end

  def set_compressed_size(buf, value)
    buf[18, 4] = [value].pack('V')
    buf[central_header_offset(buf) + 20, 4] = [value].pack('V')
  end

  def set_size(buf, value)
    buf[22, 4] = [value].pack('V')
    buf[central_header_offset(buf) + 24, 4] = [value].pack('V')
  end

  # Insert padding after the entry data, enlarging the declared compressed
  # size to match, and fix up the central directory offset.
  def pad(buf, amount)
    buf = buf.dup
    start, csize = data_region(buf)
    buf[start + csize, 0] = "\0".b * amount
    set_compressed_size(buf, csize + amount)
    eocd = buf.rindex("PK\x05\x06".b)
    buf[eocd + 16, 4] = [buf[eocd + 16, 4].unpack1('V') + amount].pack('V')
    buf
  end

  def shrink_size(buf, amount)
    buf = buf.dup
    set_size(buf, buf[22, 4].unpack1('V') - amount)
    buf
  end
end
