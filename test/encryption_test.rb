# frozen_string_literal: true

require 'tmpdir'
require_relative 'test_helper'

class EncryptionTest < Minitest::Test
  DATA_DIR = 'test/data'
  ENCRYPT_ZIP_TEST_FILE = 'zipWithEncryption.zip'
  AES_128_ZIP_TEST_FILE = 'zip-aes-128.zip'
  AES_256_ZIP_TEST_FILE = 'zip-aes-256.zip'
  AES_KEKA_ZIP_TEST_FILE = 'aes-keka.zip'
  INPUT_FILE1 = 'file1.txt'
  INPUT_FILE2 = 'file2.txt'
  INPUT_FILE3 = 'zip-aes-128.txt'
  INPUT_FILE4 = 'zip-aes-256.txt'
  INPUT_FILE5 = 'mimetype'

  LOCAL_HEADER = "PK\x03\x04".b
  CENTRAL_HEADER = "PK\x01\x02".b
  FLAGS_DISAGREE = 'local and central headers disagree about whether it is encrypted'

  def setup
    Zip.default_compression = ::Zlib::DEFAULT_COMPRESSION
  end

  def teardown
    Zip.reset!
  end

  def test_encrypt
    content = File.read("#{DATA_DIR}/#{INPUT_FILE1}")
    test_filename = 'top_secret_file.txt'

    password = 'swordfish'

    encrypted_zip = Zip::OutputStream.write_buffer(
      ::StringIO.new,
      encrypter: Zip::TraditionalEncrypter.new(password)
    ) do |out|
      out.put_next_entry(test_filename)
      out.write content
    end

    Zip::InputStream.open(
      encrypted_zip, decrypter: Zip::TraditionalDecrypter.new(password)
    ) do |zis|
      entry = zis.get_next_entry
      assert_equal test_filename, entry.name
      assert_equal 1_327, entry.size
      assert_equal content, zis.read
    end
  end

  def test_encrypt_data_descriptors
    encrypter = Zip::TraditionalEncrypter.new('password')
    decrypter = Zip::TraditionalDecrypter.new('password')
    contents = { 'dir/' => nil, 'dir/a.txt' => 'a' * 100, 'dir/b.txt' => 'b' }

    # The sizes take 8 bytes each if the local header has a Zip64 field.
    { false => 'VVQ<Q<', :zip64 => 'VVVV' }.each do |suppress, format|
      buffer = Zip::OutputStream.write_buffer(
        encrypter: encrypter, suppress_extra_fields: suppress
      ) do |zos|
        contents.each do |name, content|
          zos.put_next_entry(name)
          zos.write(content) if content
        end
      end

      # Each entry has to start where the one before it, with its descriptor, ends.
      offset = 0
      Zip::InputStream.open(buffer, decrypter: decrypter) do |zis|
        contents.each do |name, content|
          entry = zis.get_next_entry
          assert_equal(name, entry.name)
          assert_equal(offset, entry.local_header_offset)
          offset = entry.next_header_offset

          if content.nil?
            assert_equal(0, entry.gp_flags & 0b1001)
            next
          end

          assert_equal(0b1001, entry.gp_flags & 0b1001)
          assert_equal(!suppress, entry.zip64?)
          assert_equal(content, zis.read)

          descriptor = [0x08074b50, entry.crc, entry.compressed_size, entry.size].pack(format)
          assert_equal(descriptor, buffer.string[offset, descriptor.bytesize])
          offset += descriptor.bytesize
        end

        assert_nil(zis.get_next_entry)
      end
      assert_equal("PK\x01\x02", buffer.string[offset, 4]) # The central directory.
    end
  end

  def test_decrypt
    Zip::InputStream.open(
      "#{DATA_DIR}/#{ENCRYPT_ZIP_TEST_FILE}",
      decrypter: Zip::TraditionalDecrypter.new('password')
    ) do |zis|
      entry = zis.get_next_entry
      assert_equal INPUT_FILE1, entry.name
      assert_equal 1_327, entry.size
      assert_equal ::File.read("#{DATA_DIR}/#{INPUT_FILE1}"), zis.read

      entry = zis.get_next_entry
      assert_equal INPUT_FILE2, entry.name
      assert_equal 41_234, entry.size
      assert_equal ::File.read("#{DATA_DIR}/#{INPUT_FILE2}"), zis.read
    end
  end

  # The compressed size of a traditionally encrypted entry includes its 12
  # byte encryption header, so nothing past the end of its data is read.
  def test_decrypt_reads_to_the_end_of_the_entry_data
    io = ::StringIO.new(::File.binread("#{DATA_DIR}/#{ENCRYPT_ZIP_TEST_FILE}"))
    Zip::InputStream.open(io, decrypter: Zip::TraditionalDecrypter.new('password')) do |zis|
      entry = zis.get_next_entry
      zis.read
      assert_equal(entry.next_header_offset, io.tell)

      entry = zis.get_next_entry
      zis.read
      assert_equal(entry.next_header_offset, io.tell)
    end
  end

  def test_decrypt_with_wrong_password
    error = assert_raises(Zip::DecompressionError) do
      Zip::InputStream.open(
        "#{DATA_DIR}/#{ENCRYPT_ZIP_TEST_FILE}",
        decrypter: Zip::TraditionalDecrypter.new('wrong_password')
      ) do |zis|
        zis.get_next_entry
        zis.read
      end
    end
    assert_match(/Zlib error \('.+'\) while inflating\./, error.message)
  end

  def test_aes_128_decrypt
    Zip::InputStream.open(
      "#{DATA_DIR}/#{AES_128_ZIP_TEST_FILE}",
      decrypter: Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_128_BIT)
    ) do |zis|
      entry = zis.get_next_entry
      assert_equal INPUT_FILE3, entry.name
      assert_equal 11, entry.size
      assert_equal ::File.read("#{DATA_DIR}/#{INPUT_FILE3}"), zis.read
    end
  end

  def test_aes_256_decrypt
    Zip::InputStream.open(
      "#{DATA_DIR}/#{AES_256_ZIP_TEST_FILE}",
      decrypter: Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      [INPUT_FILE3, INPUT_FILE4].each do |entry_name|
        entry = zis.get_next_entry
        assert entry
        assert_equal entry_name, entry.name
        assert entry.encrypted?
        assert_equal 11, entry.size

        file_stream = ::File.new("#{DATA_DIR}/#{INPUT_FILE3}")

        assert_equal file_stream.read(3), zis.read(3) # Ensure read with maxlen
        assert_equal file_stream.read(1), zis.read(1) # Ensure read after a read doesn't cause integrity issues
        file_stream.rewind
        zis.rewind
        assert_equal file_stream.read, zis.read # Ensure read after a rewind doesn't cause integrity issues
        file_stream.close
      end

      assert_nil zis.get_next_entry
    end
  end

  def test_aes_256_entry_decrypt
    zip_file = Zip::File.new("#{DATA_DIR}/#{AES_256_ZIP_TEST_FILE}")
    entries = zip_file.entries
    assert_equal 2, entries.size # Ensure central directory can be read when zip is encrypted

    decrypter = Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)

    [INPUT_FILE3, INPUT_FILE4].each do |entry_name|
      entry = zip_file.find_entry(entry_name)
      assert entry
      assert entry.encrypted?

      entry.get_input_stream(decrypter: decrypter) do |entry_stream|
        input_file_stream = ::File.open("#{DATA_DIR}/#{entry_name}", 'rb')
        assert_equal input_file_stream.read(2), entry_stream.read(2)
        assert_equal input_file_stream.read, entry_stream.read
      end
    end
  end

  def test_aes_encrypt
    content = File.read("#{DATA_DIR}/#{INPUT_FILE1}")
    test_filename = 'top_secret_file.txt'
    password = 'swordfish'

    [
      Zip::AESEncryption::STRENGTH_128_BIT,
      Zip::AESEncryption::STRENGTH_256_BIT
    ].each do |strength|
      encrypted_zip = Zip::OutputStream.write_buffer(
        StringIO.new,
        encrypter: Zip::AESEncrypter.new(password, strength)
      ) do |out|
        out.put_next_entry(test_filename)
        out.write content
      end

      Zip::InputStream.open(
        encrypted_zip, decrypter: Zip::AESDecrypter.new(password, strength)
      ) do |zis|
        entry = zis.get_next_entry
        assert_equal test_filename, entry.name
        assert_equal 1_327, entry.size
        assert_equal content, zis.read
        assert entry.aes?
        assert entry.encrypted?
        assert_equal 0, entry.crc
        assert_equal Zip::Entry::DEFLATED, entry.compression_method
        assert_equal Zip::AESEncryption::VERSION_AE_2, entry.extra[:aes].vendor_version
        assert_equal strength, entry.extra[:aes].encryption_strength
      end
    end
  end

  def test_aes_encrypt_stored
    content = File.read("#{DATA_DIR}/#{INPUT_FILE1}")
    test_filename = 'top_secret_file.txt'
    password = 'swordfish'

    encrypted_zip = Zip::OutputStream.write_buffer(
      StringIO.new,
      encrypter: Zip::AESEncrypter.new(password, Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |out|
      out.put_next_entry(test_filename, '', Zip::ExtraField.new, Zip::Entry::STORED)
      out.write content
    end

    refute_includes encrypted_zip.string, content[0, 64]

    Zip::InputStream.open(
      encrypted_zip, decrypter: Zip::AESDecrypter.new(password, Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      entry = zis.get_next_entry
      assert_equal content, zis.read
      assert_equal Zip::Entry::STORED, entry.compression_method
    end
  end

  def test_aes_encrypt_wrong_password
    encrypted_zip = Zip::OutputStream.write_buffer(
      StringIO.new,
      encrypter: Zip::AESEncrypter.new('swordfish', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |out|
      out.put_next_entry('secret.txt')
      out.write 'top secret content'
    end

    error = assert_raises(Zip::Error) do
      Zip::InputStream.open(
        encrypted_zip,
        decrypter: Zip::AESDecrypter.new('wrong_password', Zip::AESEncryption::STRENGTH_256_BIT)
      ) do |zis|
        zis.get_next_entry
        zis.read
      end
    end
    assert_equal 'Bad password', error.message
  end

  def test_aes_encrypt_with_directory
    password = 'swordfish'
    strength = Zip::AESEncryption::STRENGTH_256_BIT

    encrypted_zip = Zip::OutputStream.write_buffer(
      StringIO.new,
      encrypter: Zip::AESEncrypter.new(password, strength)
    ) do |out|
      out.put_next_entry('adir/')
      out.put_next_entry('adir/file.txt')
      out.write 'hello directory world'
    end

    Zip::InputStream.open(
      encrypted_zip, decrypter: Zip::AESDecrypter.new(password, strength)
    ) do |zis|
      dir_entry = zis.get_next_entry
      assert_equal 'adir/', dir_entry.name
      refute dir_entry.encrypted?
      refute dir_entry.aes?
      assert_equal 0, dir_entry.gp_flags

      file_entry = zis.get_next_entry
      assert_equal 'adir/file.txt', file_entry.name
      assert file_entry.encrypted?
      assert file_entry.aes?
      assert_equal 'hello directory world', zis.read
    end
  end

  def test_aes_encrypt_via_entry
    password = 'swordfish'
    strength = Zip::AESEncryption::STRENGTH_256_BIT
    content = 'hello via Zip::File'

    encrypted_zip = Zip::OutputStream.write_buffer(
      StringIO.new,
      encrypter: Zip::AESEncrypter.new(password, strength)
    ) do |out|
      out.put_next_entry('secret.txt')
      out.write content
    end

    zip_file = Zip::File.open_buffer(encrypted_zip)
    entry = zip_file.find_entry('secret.txt')
    assert entry.encrypted?

    entry.get_input_stream(decrypter: Zip::AESDecrypter.new(password, strength)) do |entry_stream|
      assert_equal content, entry_stream.read
    end
  end

  def test_aes_decrypt_keka
    Zip::InputStream.open(
      "#{DATA_DIR}/#{AES_KEKA_ZIP_TEST_FILE}",
      decrypter: Zip::AESDecrypter.new('swordfish', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      entry = zis.get_next_entry
      assert_equal INPUT_FILE2, entry.name
      assert_equal 41_234, entry.size
      assert_equal ::File.read("#{DATA_DIR}/#{INPUT_FILE2}"), zis.read

      entry = zis.get_next_entry
      assert_equal INPUT_FILE5, entry.name
      assert_equal 20, entry.size
      assert_equal ::File.read("#{DATA_DIR}/#{INPUT_FILE5}"), zis.read
    end
  end

  # An entry with an AES extra field that rubyzip cannot use is rejected with
  # an error when it is read, rather than being silently left out along with
  # every entry after it.
  def test_aes_unsupported_vendor_id_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x02\x00XX\x03\x08\x00".b)
    assert_aes_entry_rejected(zip, 'unsupported AES vendor ID XX')
  end

  def test_aes_unsupported_version_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x09\x00AE\x03\x08\x00".b)
    assert_aes_entry_rejected(zip, 'unsupported AES version 9')
  end

  def test_aes_unsupported_strength_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x02\x00AE\x07\x08\x00".b)
    assert_aes_entry_rejected(zip, 'unsupported AES strength 7')
  end

  def test_aes_truncated_extra_field_is_rejected
    # Only 5 of the 7 bytes belong to the AES field, so it has no compression method.
    zip = aes_zip_with_extra_field("\x01\x99\x05\x00\x02\x00AE\x03\x08\x00".b)
    assert_aes_entry_rejected(zip, 'AES extra field is missing its compression method')
  end

  def test_aes_rejected_entry_after_a_good_entry
    zip = aes_zip_with_extra_field(
      "\x01\x99\x07\x00\x02\x00AE\x07\x08\x00".b, names: ['first.txt', 'secret.txt'], bad: 1
    )

    error = assert_raises(Zip::InvalidEntryError) { Zip::File.open_buffer(zip) }
    assert_equal('secret.txt', error.entry_name)

    Zip::InputStream.open(
      StringIO.new(zip),
      decrypter: Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      assert_equal('first.txt', zis.get_next_entry.name)
      assert_equal('hello', zis.read)

      error = assert_raises(Zip::InvalidEntryError) { zis.get_next_entry }
      assert_equal('secret.txt', error.entry_name)
    end
  end

  # The local and central directory headers must hold the same AES extra
  # field, otherwise one of them is wrong, and Zip::File cannot tell which.
  def test_aes_local_version_mismatch_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x01\x00AE\x03\x08\x00".b, central: false)
    assert_aes_records_mismatch_rejected(zip)
  end

  def test_aes_local_strength_mismatch_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x02\x00AE\x01\x08\x00".b, central: false)
    assert_aes_records_mismatch_rejected(zip)
  end

  # The local header now says the data is stored, so InputStream rejects it.
  def test_aes_local_compression_method_mismatch_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x02\x00AE\x03\x00\x00".b, central: false)
    assert_aes_records_mismatch_rejected(zip, local_readable: false)
  end

  def test_aes_central_compression_method_mismatch_is_rejected
    zip = aes_zip_with_extra_field("\x01\x99\x07\x00\x02\x00AE\x03\x00\x00".b, local: false)
    assert_aes_records_mismatch_rejected(zip)
  end

  # The sizes in the headers are not covered by the AES authentication code,
  # so an entry whose sizes cannot be right is rejected.
  def test_aes_compressed_size_too_small_is_rejected
    zip = aes_zip
    zip[18, 4] = [27].pack('V') # Less than the AES-256 header and MAC (28 bytes).

    assert_aes_entry_rejected_when_read(
      zip, 'compressed size is too small for AES encrypted data'
    )
  end

  def test_aes_stored_size_mismatch_is_rejected
    zip = aes_zip(Zip::Entry::STORED)
    zip[22, 4] = [6].pack('V') # The stored data is 5 bytes.

    assert_aes_entry_rejected_when_read(
      zip, 'stored AES encrypted data does not match its uncompressed size'
    )
  end

  # Whether an entry is encrypted is reported from the central directory, so
  # its data must not be read as plaintext because the local header disagrees.
  def test_aes_local_encryption_flag_cleared_is_rejected
    [Zip::Entry::STORED, Zip::Entry::DEFLATED].each do |method|
      zip = forge_plaintext(aes_zip(method), method, central: false)

      assert_forged_entry_rejected(zip, FLAGS_DISAGREE, aes_decrypter)
      assert_forged_entry_rejected(zip, FLAGS_DISAGREE, aes_decrypter('wrong_password'))
    end
  end

  def test_aes_central_encryption_flag_cleared_is_rejected
    zip = aes_zip
    clear_encryption_flag(zip, CENTRAL_HEADER)

    assert_forged_entry_rejected(zip, FLAGS_DISAGREE, aes_decrypter, encrypted: false)
  end

  def test_aes_record_without_encryption_flags_is_rejected
    [Zip::Entry::STORED, Zip::Entry::DEFLATED].each do |method|
      zip = forge_plaintext(aes_zip(method), method)
      reason = 'it has an AES extra field but is not marked as encrypted'

      assert_forged_entry_rejected(zip, reason, aes_decrypter, encrypted: false)
      assert_aes_entry_rejected_when_read(zip, reason)
    end
  end

  def test_traditional_local_encryption_flag_cleared_is_rejected
    encrypter = Zip::TraditionalEncrypter.new('password')
    zip = encrypted_zip(encrypter, Zip::Entry::STORED)
    zip = forge_plaintext(zip, Zip::Entry::STORED, central: false)

    assert_forged_entry_rejected(zip, FLAGS_DISAGREE, Zip::TraditionalDecrypter.new('password'))
  end

  def test_extract_with_local_encryption_flag_cleared_leaves_no_file
    zip = forge_plaintext(aes_zip, Zip::Entry::DEFLATED, central: false)

    Dir.mktmpdir do |dir|
      Zip::File.open_buffer(StringIO.new(zip)) do |zip_file|
        assert_raises(Zip::InvalidEntryError) do
          zip_file.extract('secret.txt', destination_directory: dir)
        end
      end

      refute_path_exists(File.join(dir, 'secret.txt'))
    end
  end

  # Directories have no data to encrypt, so an AES record on one is harmless
  # and must not stop the entries after it from being read.
  def test_aes_record_on_an_unencrypted_directory_is_allowed
    aes = Zip::ExtraField.new("\x01\x99\x07\x00\x02\x00AE\x03\x00\x00".b)
    zip = Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('adir/', '', aes, Zip::Entry::STORED)
      zos.put_next_entry('adir/file.txt')
      zos << 'hello'
    end.string
    zip[8, 2] = [Zip::Entry::STORED].pack('v')

    Zip::InputStream.open(StringIO.new(zip)) do |zis|
      entry = zis.get_next_entry
      assert_equal('adir/', entry.name)
      assert(entry.aes?)
      refute(entry.encrypted?)

      assert_equal('adir/file.txt', zis.get_next_entry.name)
      assert_equal('hello', zis.read)
    end
  end

  def test_aes_read_entries_in_turns
    contents = {
      'a.bin' => Random.new(1).bytes(100_000),
      'b.bin' => Random.new(2).bytes(100_000)
    }
    encrypter = Zip::AESEncrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    zip = Zip::OutputStream.write_buffer(StringIO.new, encrypter: encrypter) do |zos|
      contents.each do |name, content|
        zos.put_next_entry(name)
        zos << content
      end
    end

    zip_file = Zip::File.open_buffer(zip)
    streams = contents.keys.map do |name|
      zip_file.get_entry(name).get_input_stream(decrypter: aes_decrypter)
    end
    read = contents.keys.to_h { |name| [name, ''.b] }
    10.times do
      read.each_value.zip(streams) { |content, stream| content << stream.read(10_000) }
    end

    assert_equal(contents, read)
    assert(streams.all?(&:eof?)) # This also checks the authentication codes.
  end

  private

  def aes_decrypter(password = 'password')
    Zip::AESDecrypter.new(password, Zip::AESEncryption::STRENGTH_256_BIT)
  end

  # Mark the entry in `zip` as not encrypted, in its local header and also,
  # unless told otherwise, in the central directory. Then overwrite the start
  # of its data with plaintext, as somebody without the password could.
  def forge_plaintext(zip, compression_method, central: true)
    data = 'EVIL!'
    if compression_method == Zip::Entry::DEFLATED
      data = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS).deflate(data, Zlib::FINISH)
    end

    clear_encryption_flag(zip, LOCAL_HEADER)
    clear_encryption_flag(zip, CENTRAL_HEADER) if central
    zip[30 + zip[26, 4].unpack('vv').sum, data.bytesize] = data
    zip
  end

  # The flags are 6 bytes into a local header, and 8 into a central one.
  def clear_encryption_flag(zip, signature)
    offset = zip.index(signature) + (signature == LOCAL_HEADER ? 6 : 8)
    assert_equal(1, zip.getbyte(offset) & 1)
    zip.setbyte(offset, zip.getbyte(offset) & ~1)
  end

  def assert_forged_entry_rejected(zip, reason, decrypter, encrypted: true)
    Zip::File.open_buffer(StringIO.new(zip)) do |zip_file|
      entry = zip_file.find_entry('secret.txt')
      assert_equal(encrypted, entry.encrypted?)

      error = assert_raises(Zip::InvalidEntryError) do
        entry.get_input_stream(decrypter: decrypter, &:read)
      end
      assert_equal('secret.txt', error.entry_name)
      assert_equal("Entry 'secret.txt' cannot be read: #{reason}.", error.message)
    end
  end

  def assert_aes_entry_rejected_when_read(zip, reason)
    Zip::InputStream.open(
      StringIO.new(zip),
      decrypter: Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      error = assert_raises(Zip::InvalidEntryError) { zis.get_next_entry }
      assert_equal('secret.txt', error.entry_name)
      assert_equal("Entry 'secret.txt' cannot be read: #{reason}.", error.message)
    end
  end

  # Write an AES-256 encrypted zip with a single entry, `secret.txt`, whose
  # sizes are in its local header rather than in a Zip64 extra field.
  def aes_zip(compression_method = Zip::Entry::DEFLATED)
    encrypter = Zip::AESEncrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    encrypted_zip(encrypter, compression_method)
  end

  def encrypted_zip(encrypter, compression_method)
    Zip.write_zip64_support = false
    Zip::OutputStream.write_buffer(StringIO.new, encrypter: encrypter) do |zos|
      zos.put_next_entry('secret.txt', '', Zip::ExtraField.new, compression_method)
      zos << 'hello'
    end.string
  end

  def assert_aes_entry_rejected(zip, reason)
    error = assert_raises(Zip::InvalidEntryError) { Zip::File.open_buffer(zip) }
    assert_equal('secret.txt', error.entry_name)
    assert_equal("Entry 'secret.txt' cannot be read: #{reason}.", error.message)

    Zip::InputStream.open(StringIO.new(zip)) do |zis|
      error = assert_raises(Zip::InvalidEntryError) { zis.get_next_entry }
      assert_equal("Entry 'secret.txt' cannot be read: #{reason}.", error.message)
    end
  end

  # Zip::File rejects the entry. InputStream only reads the local header, so
  # it still reads the entry if its local header is right on its own.
  def assert_aes_records_mismatch_rejected(zip, local_readable: true)
    error = assert_raises(Zip::InvalidEntryError) { Zip::File.open_buffer(zip) }
    assert_equal('secret.txt', error.entry_name)
    assert_equal("Entry 'secret.txt' cannot be read: AES extra field records do not match.", error.message)
    return unless local_readable

    Zip::InputStream.open(
      StringIO.new(zip),
      decrypter: Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    ) do |zis|
      assert_equal('secret.txt', zis.get_next_entry.name)
      assert_equal('hello', zis.read)
    end
  end

  # Write an AES-256 encrypted zip with an entry for each of `names`, then
  # replace the AES extra field of the entry at index `bad` with `extra`, in
  # its local and central directory headers, or only in the one asked for.
  def aes_zip_with_extra_field(extra, names: ['secret.txt'], bad: 0, local: true, central: true)
    aes = "\x01\x99\x07\x00\x02\x00AE\x03\x08\x00".b
    encrypter = Zip::AESEncrypter.new('password', Zip::AESEncryption::STRENGTH_256_BIT)
    zip = Zip::OutputStream.write_buffer(StringIO.new, encrypter: encrypter) do |zos|
      names.each do |name|
        zos.put_next_entry(name)
        zos << 'hello'
      end
    end.string

    # The local headers all come before the central directory headers.
    offsets = []
    offset = -1
    offsets << offset while (offset = zip.index(aes, offset + 1))
    assert_equal(2 * names.size, offsets.size)

    patch = []
    patch << offsets[names.size + bad] if central
    patch << offsets[bad] if local
    patch.each { |o| zip[o, aes.bytesize] = extra }
    zip
  end
end
