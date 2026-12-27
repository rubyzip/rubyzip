# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

class ReadEntryCrcTest < Minitest::Test
  ENTRY_NAME = 'data.txt'

  def setup
    Zip.write_zip64_support = false
  end

  def teardown
    Zip.reset!
  end

  # Option disabled (default path must remain unchanged).

  def test_corrupted_stored_entry_is_not_rejected_when_disabled
    Zip.validate_entry_crcs = false
    buf = build_zip('amount.txt' => ['100.00', Zip::Entry::STORED])
    tampered = buf.sub('100.00', '900.00')

    Zip::File.open_buffer(StringIO.new(tampered)) do |zf|
      assert_equal '900.00', zf.read('amount.txt')
    end
  end

  def test_sysread_zero_on_stored_entry_when_disabled
    Zip.validate_entry_crcs = false
    buf = build_zip(ENTRY_NAME => ['hello', Zip::Entry::STORED])

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      assert_equal '', zis.sysread(0)
      assert_equal 'hello', zis.sysread(5)
    end
  end

  def test_unterminated_deflate_stream_exact_read_succeeds_when_disabled
    Zip.validate_entry_crcs = false
    payload = 'hello world'
    # Flushed deflate block without a final end-of-stream block.
    deflater = Zlib::Deflate.new(nil, -Zlib::MAX_WBITS)
    unterminated = deflater.deflate(payload, Zlib::SYNC_FLUSH)
    Zip.inflater_chunk_size = unterminated.bytesize
    buf = raw_zip(ENTRY_NAME, unterminated, Zip::Entry::DEFLATED, payload.bytesize, Zlib.crc32(payload))

    [:read, :sysread].each do |method|
      Zip::InputStream.open(StringIO.new(buf)) do |zis|
        entry = zis.get_next_entry
        assert_equal payload, zis.public_send(method, entry.size), "#{method} should not read ahead"
      end
    end
  end

  # Valid entries and read APIs when enabled.

  def test_valid_stored_and_deflated_entries_succeed_when_enabled
    Zip.validate_entry_crcs = true
    buf = build_zip('stored.txt'   => ['hello stored', Zip::Entry::STORED],
                    'deflated.txt' => ['hello deflated ' * 20, Zip::Entry::DEFLATED])

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_equal 'hello stored', zf.read('stored.txt')
      assert_equal 'hello deflated ' * 20, zf.read('deflated.txt')
    end
  end

  def test_bad_crc_raises_across_all_read_methods_for_stored_and_deflated
    Zip.validate_entry_crcs = true
    payload = "line one\nline two\n"

    [Zip::Entry::STORED, Zip::Entry::DEFLATED].each do |method|
      buf = build_zip(ENTRY_NAME => [payload, method])
      bad_crc = Zlib.crc32(payload) ^ 0x1
      set_local_crc(buf, bad_crc)
      set_central_crc(buf, bad_crc)

      assert_bad_crc_error(buf, bad_crc, Zlib.crc32(payload), &:read)
      assert_bad_crc_error(buf, bad_crc, Zlib.crc32(payload)) do |zis|
        loop { break unless zis.read(5) }
      end
      assert_bad_crc_error(buf, bad_crc, Zlib.crc32(payload)) do |zis|
        loop { break unless zis.sysread(5) }
      end
      assert_bad_crc_error(buf, bad_crc, Zlib.crc32(payload)) do |zis|
        loop { break unless zis.gets }
      end
      assert_bad_crc_error(buf, bad_crc, Zlib.crc32(payload)) do |zis|
        zis.each_line.to_a
      end

      Zip::File.open_buffer(StringIO.new(buf)) do |zf|
        assert_raises(Zip::EntryCrcError) { zf.read(ENTRY_NAME) }
        Dir.mktmpdir do |dir|
          assert_raises(Zip::EntryCrcError) do
            zf.find_entry(ENTRY_NAME).extract(ENTRY_NAME, destination_directory: dir)
          end
        end
      end
    end
  end

  def test_corrupted_stored_payload_raises_entry_crc_error
    Zip.validate_entry_crcs = true
    buf = build_zip('amount.txt' => ['100.00', Zip::Entry::STORED])
    tampered = buf.sub('100.00', '900.00')

    Zip::File.open_buffer(StringIO.new(tampered)) do |zf|
      error = assert_raises(Zip::EntryCrcError) { zf.read('amount.txt') }
      assert_equal 'amount.txt', error.entry.name
      assert_equal Zlib.crc32('100.00'), error.expected_crc
      assert_equal Zlib.crc32('900.00'), error.actual_crc
      assert_match(/CRC-32 mismatch/, error.message)
    end
  end

  def test_zero_byte_entry_with_nonzero_crc_raises_on_read_and_eof
    Zip.validate_entry_crcs = true
    buf = build_zip(ENTRY_NAME => ['', Zip::Entry::STORED])
    set_local_crc(buf, 0x12345678)
    set_central_crc(buf, 0x12345678)

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      error = assert_raises(Zip::EntryCrcError) { zis.eof? }
      assert_equal 0x12345678, error.expected_crc
      assert_equal 0, error.actual_crc
    end

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_raises(Zip::EntryCrcError) { zf.read(ENTRY_NAME) }
    end
  end

  def test_truncated_stored_entry_raises_on_full_and_chunked_reads
    Zip.validate_entry_crcs = true
    payload = 'a' * 100
    buf = build_zip(ENTRY_NAME => [payload, Zip::Entry::STORED])
    header_end = buf.index(payload)
    truncated = buf.byteslice(0, header_end + 20)

    Zip::InputStream.open(StringIO.new(truncated)) do |zis|
      zis.get_next_entry
      error = assert_raises(Zip::EntryCrcError) { zis.read }
      assert_equal Zlib.crc32(payload), error.expected_crc
      assert_equal Zlib.crc32('a' * 20), error.actual_crc
    end

    Zip::InputStream.open(StringIO.new(truncated)) do |zis|
      zis.get_next_entry
      error = assert_raises(Zip::EntryCrcError) do
        loop { break unless zis.read(7) }
      end
      assert_equal Zlib.crc32(payload), error.expected_crc
      assert_equal Zlib.crc32('a' * 20), error.actual_crc
    end
  end

  def test_error_continues_to_raise_after_rescue
    Zip.validate_entry_crcs = true
    buf = build_zip(ENTRY_NAME => ['hello', Zip::Entry::STORED])
    bad_crc = Zlib.crc32('hello') ^ 0x1
    set_local_crc(buf, bad_crc)
    set_central_crc(buf, bad_crc)

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      assert_raises(Zip::EntryCrcError) { zis.read }
      assert_raises(Zip::EntryCrcError) { zis.read }
      assert_raises(Zip::EntryCrcError) { zis.eof? }
    end
  end

  def test_rewind_and_multiple_entries_reset_crc
    Zip.validate_entry_crcs = true
    buf = build_zip('first.txt'  => ['first payload', Zip::Entry::DEFLATED],
                    'second.txt' => ['second payload', Zip::Entry::STORED])

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      assert_equal 'first.txt', zis.get_next_entry.name
      assert_equal 'first payload', zis.read
      zis.rewind
      assert_equal 'first payload', zis.read

      assert_equal 'second.txt', zis.get_next_entry.name
      assert_equal 'second payload', zis.read
    end
  end

  def test_enabling_option_mid_entry_does_not_fail_valid_entry
    Zip.validate_entry_crcs = false
    buf = build_zip(ENTRY_NAME => ['abcdefghij', Zip::Entry::STORED])

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      assert_equal 'abcde', zis.read(5)
      Zip.validate_entry_crcs = true
      assert_equal 'fghij', zis.read(5)
      assert_predicate zis, :eof?
    end
  end

  def test_bit3_unknown_local_crc_skipped_on_stream_and_checked_on_file
    Zip.validate_entry_crcs = true
    payload = 'streamed payload'
    buf = build_zip(ENTRY_NAME => [payload, Zip::Entry::DEFLATED])
    # Mark bit 3 (data descriptor) and clear local CRC while keeping central CRC.
    buf[6, 2] = [buf[6, 2].unpack1('v') | 0x0008].pack('v')
    set_local_crc(buf, 0)

    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      assert_equal payload, zis.read
    end

    Zip::File.open_buffer(StringIO.new(buf)) do |zf|
      assert_equal payload, zf.read(ENTRY_NAME)
    end

    bad_central = buf.dup
    set_central_crc(bad_central, Zlib.crc32(payload) ^ 0x1)
    Zip::File.open_buffer(StringIO.new(bad_central)) do |zf|
      assert_raises(Zip::EntryCrcError) { zf.read(ENTRY_NAME) }
    end
  end

  def test_central_directory_crc_takes_precedence_over_local_header_crc
    Zip.validate_entry_crcs = true
    payload = 'hello world'
    buf = build_zip(ENTRY_NAME => [payload, Zip::Entry::DEFLATED])

    bad_central = buf.dup
    set_central_crc(bad_central, Zlib.crc32(payload) ^ 0x1)
    Zip::File.open_buffer(StringIO.new(bad_central)) do |zf|
      assert_raises(Zip::EntryCrcError) { zf.read(ENTRY_NAME) }
    end

    bad_local = buf.dup
    set_local_crc(bad_local, Zlib.crc32(payload) ^ 0x1)
    Zip::File.open_buffer(StringIO.new(bad_local)) do |zf|
      assert_equal payload, zf.read(ENTRY_NAME)
    end
  end

  def test_ae2_skips_crc_while_ae1_and_plain_entries_with_aes_decrypter_are_checked
    Zip.validate_entry_crcs = true
    payload = 'secret message'
    password = 'password'
    strength = Zip::AESEncryption::STRENGTH_256_BIT

    # AE-2 (rubyzip default): CRC is 0 in header and skipped.
    ae2_buf = aes_zip(payload, password, strength)
    Zip::InputStream.open(StringIO.new(ae2_buf), decrypter: Zip::AESDecrypter.new(password, strength)) do |zis|
      zis.get_next_entry
      assert_equal payload, zis.read
    end

    # AE-1 with valid CRC succeeds.
    ae1_good = to_ae1(ae2_buf, Zlib.crc32(payload))
    Zip::InputStream.open(StringIO.new(ae1_good), decrypter: Zip::AESDecrypter.new(password, strength)) do |zis|
      zis.get_next_entry
      assert_equal payload, zis.read
    end

    # AE-1 with wrong CRC raises EntryCrcError.
    ae1_bad = to_ae1(ae2_buf, Zlib.crc32(payload) ^ 0x1)
    Zip::InputStream.open(StringIO.new(ae1_bad), decrypter: Zip::AESDecrypter.new(password, strength)) do |zis|
      zis.get_next_entry
      assert_raises(Zip::EntryCrcError) { zis.read }
    end

    # Plain (unencrypted) entry read through an InputStream that carries an AESDecrypter.
    plain_bad = build_zip(ENTRY_NAME => [payload, Zip::Entry::STORED])
    set_local_crc(plain_bad, Zlib.crc32(payload) ^ 0x1)
    set_central_crc(plain_bad, Zlib.crc32(payload) ^ 0x1)
    Zip::InputStream.open(StringIO.new(plain_bad), decrypter: Zip::AESDecrypter.new(password, strength)) do |zis|
      zis.get_next_entry
      assert_raises(Zip::EntryCrcError) { zis.read }
    end
  end

  def test_traditional_encryption_checks_crc
    Zip.validate_entry_crcs = true
    payload = 'traditional secret'
    encrypter = Zip::TraditionalEncrypter.new('secret')
    buf = Zip::OutputStream.write_buffer(StringIO.new, encrypter: encrypter) do |os|
      entry = Zip::Entry.new('', ENTRY_NAME, compression_method: Zip::Entry::STORED)
      os.put_next_entry(entry)
      os.write(payload)
    end.string

    Zip::InputStream.open(StringIO.new(buf), decrypter: Zip::TraditionalDecrypter.new('secret')) do |zis|
      zis.get_next_entry
      assert_equal payload, zis.read
    end

    Zip::InputStream.open(StringIO.new(buf), decrypter: Zip::TraditionalDecrypter.new('wrong')) do |zis|
      zis.get_next_entry
      assert_raises(Zip::EntryCrcError) { zis.read }
    end
  end

  private

  def assert_bad_crc_error(buf, expected_crc, actual_crc)
    Zip::InputStream.open(StringIO.new(buf)) do |zis|
      zis.get_next_entry
      error = assert_raises(Zip::EntryCrcError) { yield zis }
      assert_equal expected_crc, error.expected_crc
      assert_equal actual_crc, error.actual_crc
    end
  end

  def build_zip(entries)
    Zip::OutputStream.write_buffer do |os|
      entries.each do |name, (content, method)|
        entry = Zip::Entry.new('', name, compression_method: method)
        os.put_next_entry(entry)
        os.write(content)
      end
    end.string
  end

  def aes_zip(data, password, strength)
    encrypter = Zip::AESEncrypter.new(password, strength)
    Zip::OutputStream.write_buffer(StringIO.new, encrypter: encrypter) do |os|
      entry = Zip::Entry.new('zip', ENTRY_NAME, compression_method: Zip::Entry::STORED)
      os.put_next_entry(entry)
      os.write(data)
    end.string
  end

  # Patch a single-entry AE-2 archive to AE-1 with the given CRC in both headers.
  def to_ae1(buf, crc)
    patched = buf.dup
    set_local_crc(patched, crc)
    set_central_crc(patched, crc)
    patch_aes_extra_version(patched, 30 + patched[26, 2].unpack1('v'), patched[28, 2].unpack1('v'))
    cd = central_header_offset(patched)
    patch_aes_extra_version(patched, cd + 46 + patched[cd + 28, 2].unpack1('v'), patched[cd + 30, 2].unpack1('v'))
    patched
  end

  def patch_aes_extra_version(buf, extra_start, extra_len)
    pos = extra_start
    limit = extra_start + extra_len
    while pos + 4 <= limit
      header_id, data_size = buf[pos, 4].unpack('vv')
      if header_id == 0x9901
        buf[pos + 4, 2] = [Zip::AESEncryption::VERSION_AE_1].pack('v')
        return
      end
      pos += 4 + data_size
    end
  end

  def raw_zip(name, compressed_data, method, uncompressed_size, crc)
    dos_date = 0x5421 # 2022-01-01
    local_header = [
      0x04034b50, 20, 0, method, 0, dos_date, crc,
      compressed_data.bytesize, uncompressed_size, name.bytesize, 0
    ].pack('VvvvvvVVVvv') + name.b
    cd_offset = local_header.bytesize + compressed_data.bytesize
    central_header = [
      0x02014b50, 20, 20, 0, method, 0, dos_date, crc,
      compressed_data.bytesize, uncompressed_size, name.bytesize, 0, 0, 0, 0, 0, 0
    ].pack('VvvvvvvVVVvvvvvVV') + name.b
    eocd = [
      0x06054b50, 0, 0, 1, 1, central_header.bytesize, cd_offset, 0
    ].pack('VvvvvVVv')
    local_header + compressed_data.b + central_header + eocd
  end

  def central_header_offset(buf)
    buf.index("PK\x01\x02".b)
  end

  def set_local_crc(buf, crc)
    buf[14, 4] = [crc].pack('V')
  end

  def set_central_crc(buf, crc)
    buf[central_header_offset(buf) + 16, 4] = [crc].pack('V')
  end
end
