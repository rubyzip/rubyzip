# frozen_string_literal: true

require_relative 'test_helper'

class RequireTest < Minitest::Test
  # Guards the deferred `require 'openssl'` in Zip::AESEncryption#initialize.
  # These run in a subprocess because the test suite has already loaded
  # openssl by way of the AES tests.

  # Interpreter options set in the environment are inherited by the
  # subprocess, where they can both add noise to its output and preload
  # libraries -- either of which invalidates what is measured here. Our own
  # CI runs the suite with `RUBYOPT=-v`, which makes every subprocess print
  # its version banner ahead of the script's own output.
  CLEAN_ENV = { 'RUBYOPT' => nil }.freeze

  def subprocess(script)
    lib = File.expand_path('../lib', __dir__)
    IO.popen(CLEAN_ENV, [RbConfig.ruby, '-I', lib, '-e', script], &:read)
  end

  def openssl_loaded
    "$LOADED_FEATURES.any? { |f| File.basename(f) == 'openssl.rb' }"
  end

  def test_requiring_zip_does_not_load_openssl
    assert_equal 'false', subprocess("require 'zip'; print #{openssl_loaded}")
  end

  def test_creating_an_aes_decrypter_loads_openssl
    script = "require 'zip'; " \
             "Zip::AESDecrypter.new('pwd', Zip::AESEncryption::STRENGTH_256_BIT); " \
             "print #{openssl_loaded}"

    assert_equal 'true', subprocess(script)
  end

  def test_aes_decryption_still_works_without_an_eager_require
    script = "require 'zip'; " \
             "d = Zip::AESDecrypter.new('password', Zip::AESEncryption::STRENGTH_128_BIT); " \
             "d.reset!([127, 254, 117, 113, 255, 209, 171, 131, 179, 106].pack('C*')); " \
             "print d.decrypt([34, 33, 106].map(&:chr).join) == [75, 4, 0].pack('C*')"

    assert_equal 'true', subprocess(script)
  end

  # Either of these files can be required without the rest of rubyzip, except
  # for the `English` that `zip.rb` loads.
  def test_requiring_abstract_input_stream_alone
    script = "require 'English'; require 'zip/ioextras/abstract_input_stream'; " \
             'stream = Class.new do; ' \
             'include Zip::IOExtras::AbstractInputStream; ' \
             'def produce_input(*) = (@done = true) && "one\ntwo"; ' \
             'def input_finished? = @done; ' \
             'end; ' \
             'print stream.new.gets'

    assert_equal "one\n", subprocess(script)
  end

  def test_requiring_abstract_output_stream_alone
    script = "require 'English'; require 'zip/ioextras/abstract_output_stream'; " \
             'stream = Class.new do; ' \
             'include Zip::IOExtras::AbstractOutputStream; ' \
             'def <<(data) = $stdout << data; ' \
             'end; ' \
             "stream.new.print('one', 'two'); print ' done'"

    assert_equal 'onetwo done', subprocess(script)
  end
end
