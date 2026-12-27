# frozen_string_literal: true

require_relative 'test_helper'

class ZipExtraFieldNTFSTest < Minitest::Test
  TIME = "\xC0\x81\x17\xE8B\xCE\xCF\x01".b.freeze
  OTHER_TIME = [132_000_000_000_000_000].pack('Q<').freeze

  # Build an NTFS extra field record with the given Tag1 data.
  def self.ntfs(tag1)
    body = "\x00\x00\x00\x00\x01\x00".b + [tag1.bytesize].pack('v') + tag1
    ("\x0A\x00".b + [body.bytesize].pack('v') + body).freeze
  end

  FULL = ntfs(TIME * 3)

  def test_parse
    ntfs = Zip::ExtraField::NTFS.new(FULL)
    t = Zip::DOSTime.at(1_410_496_497.405178)
    assert_equal(t, ntfs.mtime)
    assert_equal(t, ntfs.atime)
    assert_equal(t, ntfs.ctime)
  end

  def test_valid
    assert_predicate(Zip::ExtraField::NTFS.new(FULL), :valid?)
  end

  def test_valid_headers_agree
    ntfs = Zip::ExtraField::NTFS.new(FULL)
    ntfs.merge(FULL)
    assert_predicate(ntfs, :valid?)
  end

  def test_valid_built_in_code
    time = Zip::DOSTime.now
    ntfs = Zip::ExtraField::NTFS.new
    ntfs.mtime = time
    ntfs.atime = time
    ntfs.ctime = time
    assert_predicate(ntfs, :valid?)
  end

  def test_invalid_short_tag1
    refute_predicate(Zip::ExtraField::NTFS.new(self.class.ntfs(TIME)), :valid?)
    refute_predicate(Zip::ExtraField::NTFS.new(self.class.ntfs(TIME * 2)), :valid?)
  end

  def test_invalid_short_tag1_with_complete_other_header
    ntfs = Zip::ExtraField::NTFS.new(self.class.ntfs(TIME))
    ntfs.merge(FULL)
    refute_predicate(ntfs, :valid?)
  end

  def test_invalid_no_tag1
    # Only an unsupported tag (0x0002) is present.
    body = "\x00\x00\x00\x00\x02\x00\x04\x00abcd".b
    bin = "\x0A\x00".b + [body.bytesize].pack('v') + body
    refute_predicate(Zip::ExtraField::NTFS.new(bin), :valid?)
  end

  def test_invalid_no_reserved_bytes
    refute_predicate(Zip::ExtraField::NTFS.new("\x0A\x00\x02\x00\x00\x00".b), :valid?)
    refute_predicate(Zip::ExtraField::NTFS.new("\x0A\x00\x00\x00".b), :valid?)
  end

  def test_invalid_headers_disagree
    ntfs = Zip::ExtraField::NTFS.new(FULL)
    ntfs.merge(self.class.ntfs(TIME + OTHER_TIME + TIME))
    refute_predicate(ntfs, :valid?)
  end

  def test_invalid_built_in_code_with_only_mtime
    ntfs = Zip::ExtraField::NTFS.new
    refute_predicate(ntfs, :valid?)

    ntfs.mtime = Zip::DOSTime.now
    refute_predicate(ntfs, :valid?)
  end

  def test_extra_field_skips_short_tag1
    extra = Zip::ExtraField.new(self.class.ntfs(TIME))
    assert(extra.member?(:ntfs))
    assert_empty(extra.to_local_bin)
    assert_empty(extra.to_c_dir_bin)
  end

  def test_extra_field_round_trip
    extra = Zip::ExtraField.new(FULL)
    assert_equal(FULL, extra.to_local_bin.b)
    assert_equal(FULL, extra.to_c_dir_bin.b)
  end
end
