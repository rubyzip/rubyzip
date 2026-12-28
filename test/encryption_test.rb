# frozen_string_literal: true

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
end
