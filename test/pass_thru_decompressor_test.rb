# frozen_string_literal: true

require_relative 'test_helper'
require_relative 'helpers/decompressor_tests'

class PassThruDecompressorTest < Minitest::Test
  include DecompressorTests

  def setup
    super
    @file = File.new(TEST_FILE, 'rb')
    @decompressor = ::Zip::PassThruDecompressor.new(@file, File.size(TEST_FILE))
  end

  def teardown
    @file.close
  end

  def test_read_zero_does_not_advance_position_or_set_eof
    assert_equal('', @decompressor.read(0))
    refute_predicate(@decompressor, :eof?)
    assert_equal(@ref_text, @decompressor.read)
  end

  def test_truncated_stored_stream_sets_eof_on_full_read
    decompressor = ::Zip::PassThruDecompressor.new(StringIO.new('abc'), 10)
    assert_equal('abc', decompressor.read)
    assert_predicate(decompressor, :eof?)
    assert_nil(decompressor.read(5))
  end

  def test_truncated_stored_stream_sets_eof_on_chunked_read
    decompressor = ::Zip::PassThruDecompressor.new(StringIO.new('a' * 20), 100)
    assert_equal('a' * 7, decompressor.read(7))
    refute_predicate(decompressor, :eof?)
    assert_equal('a' * 7, decompressor.read(7))
    refute_predicate(decompressor, :eof?)
    assert_equal('a' * 6, decompressor.read(7))
    assert_predicate(decompressor, :eof?)
    assert_nil(decompressor.read(7))
  end
end
