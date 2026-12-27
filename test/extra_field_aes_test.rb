# frozen_string_literal: true

require_relative 'test_helper'

class ZipExtraFieldAESTest < Minitest::Test
  FULL = "\x01\x99\x07\x00\x02\x00AE\x03\x08\x00".b.freeze
  TRUNCATED = "\x01\x99\x04\x00\x02\x00AE".b.freeze
  OTHER = "\x01\x99\x07\x00\x01\x00AE\x01\x00\x00".b.freeze

  def test_parse
    aes = Zip::ExtraField::AES.new(FULL)
    assert_equal(Zip::AESEncryption::VERSION_AE_2, aes.vendor_version)
    assert_equal('AE', aes.vendor_id)
    assert_equal(Zip::AESEncryption::STRENGTH_256_BIT, aes.encryption_strength)
    assert_equal(Zip::Entry::DEFLATED, aes.compression_method)
  end

  def test_round_trip
    aes = Zip::ExtraField::AES.new(FULL)
    assert_equal(FULL, aes.to_local_bin.b)
    assert_equal(FULL, aes.to_c_dir_bin.b)
  end

  # AES is never skipped, even when incomplete: Entry rejects it on read.
  def test_always_valid
    assert_predicate(Zip::ExtraField::AES.new, :valid?)
    assert_predicate(Zip::ExtraField::AES.new(FULL), :valid?)
    assert_predicate(Zip::ExtraField::AES.new(TRUNCATED), :valid?)
  end

  def test_merge_truncated_keeps_first_values
    aes = Zip::ExtraField::AES.new(FULL)
    aes.merge(TRUNCATED)
    assert_equal(Zip::AESEncryption::STRENGTH_256_BIT, aes.encryption_strength)
    assert_equal(Zip::Entry::DEFLATED, aes.compression_method)
    assert_equal(FULL, aes.to_local_bin.b)
    refute_predicate(aes, :malformed?)
  end

  def test_merge_different_keeps_first_values
    aes = Zip::ExtraField::AES.new(FULL)
    aes.merge(OTHER)
    assert_equal(Zip::ExtraField::AES.new(FULL), aes)
    assert_predicate(aes, :malformed?)
  end

  def test_merge_fills_in_missing_values
    aes = Zip::ExtraField::AES.new(TRUNCATED)
    aes.merge(FULL)
    assert_equal(Zip::ExtraField::AES.new(FULL), aes)
    refute_predicate(aes, :malformed?)
  end

  def test_merge_same_record_is_not_malformed
    aes = Zip::ExtraField::AES.new(FULL)
    refute_predicate(aes, :malformed?)
    aes.merge(FULL)
    refute_predicate(aes, :malformed?)
  end
end
