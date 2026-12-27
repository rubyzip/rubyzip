# frozen_string_literal: true

require_relative 'test_helper'

class ZipExtraFieldUnixTest < Minitest::Test
  UID = 1000
  GID = 100

  LOCAL = "Ux\x04\x00#{[UID, GID].pack('vv')}".b.freeze
  C_DIR = "Ux\x00\x00".b.freeze
  UID_ONLY = "Ux\x02\x00#{[UID].pack('v')}".b.freeze

  def test_parse_local
    ux = Zip::ExtraField::IUnix.new(LOCAL)
    assert_equal(UID, ux.uid)
    assert_equal(GID, ux.gid)
  end

  def test_parse_c_dir
    ux = Zip::ExtraField::IUnix.new(C_DIR)
    assert_nil(ux.uid)
    assert_nil(ux.gid)
  end

  def test_parse_uid_only
    ux = Zip::ExtraField::IUnix.new(UID_ONLY)
    assert_nil(ux.uid)
    assert_nil(ux.gid)
  end

  def test_valid_local_only
    assert_predicate(Zip::ExtraField::IUnix.new(LOCAL), :valid?)
  end

  def test_valid_c_dir_then_local
    ux = Zip::ExtraField::IUnix.new(C_DIR)
    ux.merge(LOCAL)
    assert_predicate(ux, :valid?)
    assert_equal(UID, ux.uid)
    assert_equal(GID, ux.gid)
  end

  def test_valid_built_in_code
    ux = Zip::ExtraField::IUnix.new
    ux.uid = UID
    ux.gid = GID
    assert_predicate(ux, :valid?)
  end

  def test_invalid_c_dir_only
    refute_predicate(Zip::ExtraField::IUnix.new(C_DIR), :valid?)
  end

  def test_invalid_uid_only
    refute_predicate(Zip::ExtraField::IUnix.new(UID_ONLY), :valid?)

    ux = Zip::ExtraField::IUnix.new
    ux.uid = UID
    refute_predicate(ux, :valid?)
  end

  def test_invalid_headers_disagree
    ux = Zip::ExtraField::IUnix.new(LOCAL)
    ux.merge("Ux\x04\x00#{[UID, GID + 1].pack('vv')}".b)
    refute_predicate(ux, :valid?)
  end

  def test_invalid_out_of_range
    ux = Zip::ExtraField::IUnix.new
    ux.uid = 70_000
    ux.gid = GID
    refute_predicate(ux, :valid?)

    ux.uid = UID
    ux.gid = -1
    refute_predicate(ux, :valid?)
  end

  def test_extra_field_skips_c_dir_only
    extra = Zip::ExtraField.new(C_DIR)
    assert(extra.member?(:iunix))
    assert_empty(extra.to_local_bin)
    assert_empty(extra.to_c_dir_bin)
  end

  def test_extra_field_skips_out_of_range_uid
    extra = Zip::ExtraField.new
    extra.create(:iunix)
    extra[:iunix].uid = 70_000
    extra[:iunix].gid = GID
    assert_empty(extra.to_local_bin)
    assert_empty(extra.to_c_dir_bin)
  end

  def test_extra_field_round_trip
    extra = Zip::ExtraField.new(C_DIR)
    extra.merge(LOCAL, local: true)
    assert_equal(LOCAL, extra.to_local_bin.b)
    assert_equal(C_DIR, extra.to_c_dir_bin.b)
  end
end
