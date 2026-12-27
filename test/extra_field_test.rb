# frozen_string_literal: true

require_relative 'test_helper'

class ZipExtraFieldTest < Minitest::Test
  # An extra field registered after rubyzip has loaded, as a third party would.
  class RegisteredField < ::Zip::ExtraField::Generic
    HEADER_ID = +'RZ'
    register_map

    attr_reader :data

    def initialize(binstr = nil)
      super()
      @data = nil
      binstr && merge(binstr)
    end

    def merge(binstr)
      _, @data = initial_parse(binstr)
    end

    def pack_for_local
      @data.to_s
    end

    def pack_for_c_dir
      @data.to_s
    end
  end

  # An extra field class made with Class.new, which is named only when it is
  # assigned to a constant, after it has registered.
  AnonymousField = Class.new(::Zip::ExtraField::Generic) do
    const_set(:HEADER_ID, 'Ra')
    register_map
  end

  def test_registered_field
    extra = ::Zip::ExtraField.new("RZ\x03\x00abc")
    assert_instance_of(RegisteredField, extra[:registeredfield])
    assert_equal('abc', extra[:registeredfield].data)
    assert_equal("RZ\x03\x00abc", extra.to_local_bin)

    assert_instance_of(RegisteredField, ::Zip::ExtraField.new.create(:registeredfield))
    assert_predicate(RegisteredField::HEADER_ID, :frozen?)
  end

  def test_registered_anonymous_field
    assert_equal(:anonymousfield, AnonymousField.name)
    assert_instance_of(AnonymousField, ::Zip::ExtraField.new.create(:anonymousfield))
  end

  def test_id_map
    assert_equal(RegisteredField, ::Zip::ExtraField::ID_MAP['RZ'])
    assert_equal(::Zip::ExtraField::UniversalTime, ::Zip::ExtraField::ID_MAP['UT'])
    assert_predicate(::Zip::ExtraField::ID_MAP, :frozen?)
  end

  def test_new
    extra_pure = ::Zip::ExtraField.new('')
    extra_withstr = ::Zip::ExtraField.new('foo')
    extra_withstr_local = ::Zip::ExtraField.new('foo', local: true)

    assert_instance_of(::Zip::ExtraField, extra_pure)
    assert_instance_of(::Zip::ExtraField, extra_withstr)
    assert_instance_of(::Zip::ExtraField, extra_withstr_local)

    assert_equal('foo', extra_withstr[:unknown].to_c_dir_bin)
    assert_equal('foo', extra_withstr_local[:unknown].to_local_bin)
  end

  def test_unknownfield
    extra = ::Zip::ExtraField.new('foo')
    assert_equal('foo', extra[:unknown].to_c_dir_bin)

    extra.merge('a')
    assert_equal('fooa', extra[:unknown].to_c_dir_bin)

    extra.merge('barbaz')
    assert_equal('fooabarbaz', extra[:unknown].to_c_dir_bin)

    extra.merge('bar', local: true)
    assert_equal('bar', extra[:unknown].to_local_bin)
    assert_equal('fooabarbaz', extra[:unknown].to_c_dir_bin)
  end

  def test_bad_header_id
    str = "ut\x5\0\x3\250$\r@"
    ut = nil
    assert_output('', /WARNING/) do
      ut = ::Zip::ExtraField::UniversalTime.new(str)
    end
    assert_instance_of(::Zip::ExtraField::UniversalTime, ut)
    assert_nil(ut.mtime)
  end

  def test_known_field_id_without_size
    # A known field ID followed by fewer than two bytes can't hold a size,
    # so it is kept as unknown data rather than raising.
    ['UT', "UT\x01", "\x01\x00\x01"].each do |str|
      extra = ::Zip::ExtraField.new(str)

      assert_equal([:unknown], extra.keys)
      assert_equal(str.b, extra[:unknown].to_c_dir_bin.b)
    end
  end

  def test_known_field_after_valid_field_without_size
    ut = "UT\x05\x00\x01\x00\x00\x00\x00"
    extra = ::Zip::ExtraField.new("#{ut}UT\x01")

    assert_equal([:universaltime, :unknown].sort, extra.keys.sort)
    assert_equal("UT\x01".b, extra[:unknown].to_c_dir_bin.b)
  end

  def test_ntfs
    str = +"\x0A\x00 \x00\x00\x00\x00\x00\x01\x00\x18\x00\xC0\x81\x17\xE8B\xCE\xCF\x01\xC0\x81\x17\xE8B\xCE\xCF\x01\xC0\x81\x17\xE8B\xCE\xCF\x01"
    extra = ::Zip::ExtraField.new(str)
    assert(extra.member?(:ntfs))
    t = ::Zip::DOSTime.at(1_410_496_497.405178)
    assert_equal(t, extra[:ntfs].mtime)
    assert_equal(t, extra[:ntfs].atime)
    assert_equal(t, extra[:ntfs].ctime)

    assert_equal(str.force_encoding('BINARY'), extra.to_local_bin)
  end

  def test_merge
    str = "UT\x5\0\x3\250$\r@Ux\0\0"
    extra1 = ::Zip::ExtraField.new('')
    extra2 = ::Zip::ExtraField.new(str)
    assert(!extra1.member?(:universaltime))
    assert(extra2.member?(:universaltime))
    extra1.merge(str)
    assert_equal(extra1[:universaltime].mtime, extra2[:universaltime].mtime)
  end

  def test_length
    str = "UT\x5\0\x3\250$\r@Ux\x04\x00\xE8\x03\xE8\x03Te\0\0testit"
    extra = ::Zip::ExtraField.new(str)
    assert_equal(extra.local_size, extra.to_local_bin.size)
    assert_equal(extra.c_dir_size, extra.to_c_dir_bin.size)
    extra.merge('foo')
    assert_equal(extra.local_size, extra.to_local_bin.size)
    assert_equal(extra.c_dir_size, extra.to_c_dir_bin.size)
  end

  def test_to_s
    str = "UT\x5\0\x3\250$\r@Ux\x04\x00\xE8\x03\xE8\x03Te\0\0testit"
    extra = ::Zip::ExtraField.new(str)
    assert_instance_of(String, extra.to_s)

    extra_len = extra.to_s.length
    extra.merge('foo', local: true)
    assert_equal(extra_len + 3, extra.to_s.length)
  end

  def test_equality
    str = "UT\x5\0\x3\250$\r@"
    extra1 = ::Zip::ExtraField.new(str)
    extra2 = ::Zip::ExtraField.new(str)
    extra3 = ::Zip::ExtraField.new(str)
    assert_equal(extra1, extra2)

    extra2[:universaltime].mtime = ::Zip::DOSTime.now
    assert(extra1 != extra2)

    extra3.merge("Ux\x04\x00\xE8\x03\xE8\x03") # Add an IUnix extra field to extra3.
    assert(extra1 != extra3)

    extra1.merge("Ux\x04\x00\xE8\x03\xE8\x03") # Add an IUnix extra field to extra1.
    assert_equal(extra1, extra3)
  end

  def test_read_local_extra_field
    ::Zip::File.open('test/data/local_extra_field.zip') do |zf|
      ['file1.txt', 'file2.txt'].each do |file|
        entry = zf.get_entry(file)

        assert_instance_of(::Zip::ExtraField, entry.extra)
        assert_equal(1_000, entry.extra[:iunix].uid)
        assert_equal(1_000, entry.extra[:iunix].gid)
      end
    end
  end

  def test_load_unknown_extra_field
    ::Zip::File.open('test/data/osx-archive.zip') do |zf|
      zf.each do |entry|
        # Check that there is only one occurance of the 'ux' extra field.
        assert_equal(0, entry.extra[:unknown].to_c_dir_bin.rindex('ux'))
        assert_equal(0, entry.extra[:unknown].to_local_bin.rindex('ux'))
      end
    end
  end

  def test_suppress_fields
    str = "UT\x5\0\x3\250$\r@Ux\0\0Te\0\0testit".b
    extra = Zip::ExtraField.new(str)
    extra.merge("\x01\x99\a\x00\x01\x00AE\x80\b\x00".b) # AES
    extra.merge("Ux\x04\x00\xE8\x03\xE8\x03") # IUnix
    extra.create(:ntfs)
    extra.create(:zip64)
    extra.merge('foo')

    # Check no errors are caused by these no-op calls.
    extra.suppress_fields!(false)
    extra.suppress_fields!(nil)
    extra.suppress_fields!([])
    extra.suppress_fields!(:non_existent_field)

    assert(extra.member?(:aes))
    assert(extra.member?(:iunix))
    assert(extra.member?(:ntfs))
    assert(extra.member?(:universaltime))
    assert(extra.member?(:unknown))
    assert(extra.member?(:zip64))

    # Suppress only the zip64 field.
    extra.suppress_fields!(:zip64)
    assert(extra.member?(:aes))
    assert(extra.member?(:iunix))
    assert(extra.member?(:ntfs))
    assert(extra.member?(:universaltime))
    assert(extra.member?(:unknown))
    refute(extra.member?(:zip64))

    # Suppress a mix of fields, including a non-suppressible field.
    extra.suppress_fields!([:aes, :iunix, :universaltime])
    assert(extra.member?(:aes))
    refute(extra.member?(:iunix))
    assert(extra.member?(:ntfs))
    refute(extra.member?(:universaltime))
    assert(extra.member?(:unknown))
    refute(extra.member?(:zip64))

    # Suppress all suppressible fields that are left.
    extra.suppress_fields!(true)
    assert(extra.member?(:aes))
    refute(extra.member?(:iunix))
    refute(extra.member?(:ntfs))
    refute(extra.member?(:universaltime))
    refute(extra.member?(:unknown))
    refute(extra.member?(:zip64))
    assert_equal(1, extra.keys.size)
  end

  def test_invalid_fields_are_not_written
    iunix = "Ux\x04\x00\xE8\x03\xE8\x03".b
    bad_ut = "UT\x01\x00\x01".b # Claims mtime, but doesn't have it.
    extra = ::Zip::ExtraField.new(bad_ut + iunix)
    extra.merge('foo')

    assert(extra.member?(:universaltime))
    refute_predicate(extra[:universaltime], :valid?)
    assert_predicate(extra[:iunix], :valid?)

    # IUnix has no data in the central directory header.
    assert_equal("Ux\x00\x00foo".b, extra.to_c_dir_bin)
    assert_equal(iunix, extra.to_local_bin)
    assert_equal(extra.to_c_dir_bin.bytesize, extra.c_dir_size)
    assert_equal(extra.to_local_bin.bytesize, extra.local_size)
  end

  def test_warn_invalid_fields_once
    extra = ::Zip::ExtraField.new("UT\x01\x00\x01".b)

    assert_output('', /skipping invalid 'universaltime' extra field in zip entry 'test.txt'/) do
      extra.warn_invalid_fields('test.txt')
    end

    assert_silent { extra.warn_invalid_fields('test.txt') }
  end

  def test_no_warning_for_valid_fields
    extra = ::Zip::ExtraField.new("UT\x05\x00\x01PS>A".b)
    assert_silent { extra.warn_invalid_fields('test.txt') }
  end

  # Zip64 is never skipped, as the entry's headers depend on it.
  def test_zip64_always_valid
    extra = ::Zip::ExtraField.new
    zip64 = extra.create(:zip64)
    assert_predicate(zip64, :valid?)

    zip64.original_size = 5_000_000_000
    assert_predicate(zip64, :valid?)
    refute_empty(extra.to_c_dir_bin)
  end

  # Values that the header says are in the Zip64 field, but that are not, are
  # returned as nil rather than as the 0xFFFFFFFF placeholder.
  def test_zip64_parse_with_missing_values
    zip64 = ::Zip::ExtraField::Zip64.new("\x01\x00\x08\x00".b + [42].pack('Q<'))
    assert_equal([42, nil, 10, nil], zip64.parse(0xFFFFFFFF, 0xFFFFFFFF, 10))

    zip64 = ::Zip::ExtraField::Zip64.new("\x01\x00\x03\x00abc".b)
    assert_equal([nil, 5, nil, nil], zip64.parse(0xFFFFFFFF, 5, 0xFFFFFFFF))
  end

  def test_zip64_parse_with_all_values
    zip64 = ::Zip::ExtraField::Zip64.new("\x01\x00\x1C\x00".b + [1, 2, 3, 4].pack('Q<Q<Q<V'))
    assert_equal([1, 2, 3, 4], zip64.parse(0xFFFFFFFF, 0xFFFFFFFF, 0xFFFFFFFF, 0xFFFF))

    zip64 = ::Zip::ExtraField::Zip64.new("\x01\x00\x08\x00".b + [1].pack('Q<'))
    assert_equal([5, 6, 1, nil], zip64.parse(5, 6, 0xFFFFFFFF))
  end
end
