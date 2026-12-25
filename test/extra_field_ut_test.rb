# frozen_string_literal: true

require_relative 'test_helper'

class ZipExtraFieldUTTest < Minitest::Test
  PARSE_TESTS = [
    ["UT\x05\x00\x01PS>A", 0b001, true, true, false],
    ["UT\x05\x00\x02PS>A", 0b010, false, true, true],
    ["UT\x05\x00\x04PS>A", 0b100, true, false, true],
    ["UT\x09\x00\x03PS>APS>A", 0b011, false, true, false],
    ["UT\x09\x00\x05PS>APS>A", 0b101, true, false, false],
    ["UT\x09\x00\x06PS>APS>A", 0b110, false, false, true],
    ["UT\x13\x00\x07PS>APS>APS>A", 0b111, false, false, false]
  ].freeze

  def test_parse
    PARSE_TESTS.each do |bin, flags, a, c, m|
      ut = ::Zip::ExtraField::UniversalTime.new(bin)
      assert_equal(flags, ut.flag)
      assert_predicate(ut, :valid?)
      assert(ut.atime.nil? == a)
      assert(ut.ctime.nil? == c)
      assert(ut.mtime.nil? == m)
    end
  end

  def test_merge_local_times_after_central_directory
    field = ::Zip::ExtraField::UniversalTime.new
    field.mtime = Time.utc(2021, 4, 8)
    field.atime = Time.utc(2020, 8, 7)
    field.ctime = Time.utc(2018, 1, 2)

    merged = ::Zip::ExtraField::UniversalTime.new(field.to_c_dir_bin)
    merged.merge(field.to_local_bin)

    assert_equal(field.mtime, merged.mtime)
    assert_equal(field.atime, merged.atime)
    assert_equal(field.ctime, merged.ctime)
    assert_predicate(merged, :valid?)
  end

  def test_valid_built_in_code
    ut = ::Zip::ExtraField::UniversalTime.new
    assert_predicate(ut, :valid?)

    ut.mtime = ::Zip::DOSTime.now
    ut.atime = ::Zip::DOSTime.now
    assert_predicate(ut, :valid?)
  end

  def test_valid_c_dir_only
    # Flags claim mtime, and it is present.
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x01PS>A")
    assert_predicate(ut, :valid?)

    # Flags claim atime and ctime, which are only ever in the local header.
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x01\x00\x06")
    assert_predicate(ut, :valid?)
    assert_equal("UT\x01\x00\x00".b, ut.to_local_bin.b)
  end

  def test_invalid_c_dir_missing_mtime
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x01\x00\x01")
    refute_predicate(ut, :valid?)
  end

  # Some archivers only flag the times that a central directory header
  # carries, rather than those in the local header, which is still valid.
  def test_merge_c_dir_with_fewer_flags_than_local
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x01PS>A")
    ut.merge("UT\x09\x00\x03PS>AQS>A")

    assert_predicate(ut, :valid?)
    assert_equal(0b011, ut.flag)
    assert_equal('PS>A'.unpack1('l<'), ut.mtime.to_i)
    assert_equal('QS>A'.unpack1('l<'), ut.atime.to_i)
    assert_nil(ut.ctime)
    assert_equal("UT\x09\x00\x03PS>AQS>A".b, ut.to_local_bin.b)
    assert_equal("UT\x05\x00\x03PS>A".b, ut.to_c_dir_bin.b)
  end

  def test_invalid_c_dir_with_fewer_flags_disagree_on_mtime
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x01PS>A")
    ut.merge("UT\x09\x00\x03QS>APS>A")
    refute_predicate(ut, :valid?)
  end

  def test_invalid_local_with_fewer_flags_than_c_dir
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x03PS>A")
    ut.merge("UT\x05\x00\x01PS>A")
    refute_predicate(ut, :valid?)
  end

  def test_invalid_headers_disagree_on_flags
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x01PS>A")
    ut.merge("UT\x05\x00\x02PS>A")
    refute_predicate(ut, :valid?)
  end

  # This archive's central directory UT fields only flag mtime, while its
  # local UT fields flag mtime and atime.
  def test_zip64_sample_keeps_universal_time
    original = ::Zip::File.open('test/data/zip64-sample.zip') do |zf|
      zf.entries.to_h { |e| [e.name, e.extra[:universaltime]] }
    end

    # Add an entry so that the existing entries are rewritten.
    buffer = nil
    _, err = capture_io do
      zf = ::Zip::File.open_buffer(::File.binread('test/data/zip64-sample.zip'))
      zf.get_output_stream('new.txt') { |os| os << 'new' }
      buffer = zf.write_buffer
    end
    refute_match(/skipping invalid/, err)

    ::Zip::File.open_buffer(buffer.string) do |zf|
      assert_equal((original.keys + ['new.txt']).sort, zf.entries.map(&:name).sort)
      zf.entries.each do |e|
        next if e.name == 'new.txt'

        ut = e.extra[:universaltime]
        refute_nil(ut, e.name)
        assert_predicate(ut, :valid?, e.name)
        assert_equal(0b011, ut.flag, e.name)
        assert_equal(original[e.name].mtime.to_i, ut.mtime.to_i, e.name)
        assert_equal(original[e.name].atime.to_i, ut.atime.to_i, e.name)
      end
    end
  end

  def test_invalid_headers_disagree_on_mtime
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x01PS>A")
    ut.merge("UT\x05\x00\x01QS>A")
    refute_predicate(ut, :valid?)
  end

  def test_invalid_size_zero
    refute_predicate(::Zip::ExtraField::UniversalTime.new("UT\x00\x00"), :valid?)
    refute_predicate(::Zip::ExtraField::UniversalTime.new("UT\x00"), :valid?)
  end

  def test_c_dir_only_does_not_write_missing_times
    # The record claims all three times, but only carries mtime. This is
    # normal for a central directory header, but it could also be a
    # truncated local header: either way, only write the times we have.
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x05\x00\x07PS>A")
    assert_predicate(ut, :valid?)
    assert_equal("UT\x05\x00\x01PS>A".b, ut.to_local_bin.b)
    assert_equal("UT\x05\x00\x01PS>A".b, ut.to_c_dir_bin.b)
  end

  def test_parse_size_zero
    ut = ::Zip::ExtraField::UniversalTime.new("UT\x00")
    assert_equal(0b000, ut.flag)
    assert_nil(ut.atime)
    assert_nil(ut.ctime)
    assert_nil(ut.mtime)
  end

  def test_parse_size_nil
    ut = ::Zip::ExtraField::UniversalTime.new('UT')
    assert_equal(0b000, ut.flag)
    assert_nil(ut.atime)
    assert_nil(ut.ctime)
    assert_nil(ut.mtime)
  end

  def test_parse_nil
    ut = ::Zip::ExtraField::UniversalTime.new
    assert_equal(0b000, ut.flag)
    assert_nil(ut.atime)
    assert_nil(ut.ctime)
    assert_nil(ut.mtime)
  end

  def test_set_clear_times
    time = ::Zip::DOSTime.now
    ut = ::Zip::ExtraField::UniversalTime.new
    assert_equal(0b000, ut.flag)

    ut.mtime = time
    assert_equal(0b001, ut.flag)
    assert_equal(time, ut.mtime)

    ut.ctime = time
    assert_equal(0b101, ut.flag)
    assert_equal(time, ut.ctime)

    ut.atime = time
    assert_equal(0b111, ut.flag)
    assert_equal(time, ut.atime)

    ut.ctime = nil
    assert_equal(0b011, ut.flag)
    assert_nil ut.ctime

    ut.mtime = nil
    assert_equal(0b010, ut.flag)
    assert_nil ut.mtime

    ut.atime = nil
    assert_equal(0b000, ut.flag)
    assert_nil ut.atime
  end

  def test_pack
    time = ::Zip::DOSTime.at('PS>A'.unpack1('l<'))
    ut = ::Zip::ExtraField::UniversalTime.new
    assert_equal("\x00", ut.pack_for_local)
    assert_equal("\x00", ut.pack_for_c_dir)

    ut.mtime = time
    assert_equal("\x01PS>A", ut.pack_for_local)
    assert_equal("\x01PS>A", ut.pack_for_c_dir)

    ut.atime = time
    assert_equal("\x03PS>APS>A", ut.pack_for_local)
    assert_equal("\x03PS>A", ut.pack_for_c_dir)

    ut.ctime = time
    assert_equal("\x07PS>APS>APS>A", ut.pack_for_local)
    assert_equal("\x07PS>A", ut.pack_for_c_dir)
  end

  def test_pack_leaves_out_times_that_do_not_fit
    max = ::Zip::DOSTime.at((2**31) - 1)
    min = ::Zip::DOSTime.at(-(2**31))
    ut = ::Zip::ExtraField::UniversalTime.new

    ut.mtime = max
    ut.atime = min
    assert_equal([0b011, max.to_i, min.to_i].pack('Cl<l<'), ut.pack_for_local)
    assert_equal([0b011, max.to_i].pack('Cl<'), ut.pack_for_c_dir)

    ut.mtime = max + 1
    assert_equal([0b010, min.to_i].pack('Cl<'), ut.pack_for_local)
    assert_equal([0b010].pack('C'), ut.pack_for_c_dir)

    ut.atime = min - 1
    assert_equal("\x00", ut.pack_for_local)
    assert_equal("\x00", ut.pack_for_c_dir)
  end
end
