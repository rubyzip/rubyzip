# frozen_string_literal: true

require_relative '../test_helper'

require 'zip/filesystem'

class FileMutatingTest < Minitest::Test
  TEST_ZIP = 'test/data/generated/zipWithDirs_copy.zip'
  def setup
    FileUtils.cp('test/data/zipWithDirs.zip', TEST_ZIP)
  end

  def teardown; end

  def test_delete
    do_test_delete_or_unlink(:delete)
  end

  def test_unlink
    do_test_delete_or_unlink(:unlink)
  end

  def test_open_write
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.open('test_open_write_entry', 'w') do |f|
        f.write "This is what I'm writing"
      end
      assert_equal("This is what I'm writing",
                   zf.file.read('test_open_write_entry'))

      # Test with existing entry
      zf.file.open('file1', 'wb') do |f| # also check that 'b' option is ignored
        f.write "This is what I'm writing too"
      end
      assert_equal("This is what I'm writing too",
                   zf.file.read('file1'))
    end
  end

  def test_rename
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(Errno::ENOENT, '') do
        zf.file.rename('NoSuchFile', 'bimse')
      end
      zf.file.rename('file1', 'newNameForFile1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert(!zf.file.exists?('file1'))
      assert(zf.file.exists?('newNameForFile1'))
    end
  end

  def test_chmod
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.chmod(0o765, 'file1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(0o100765, zf.file.stat('file1').mode)
    end
  end

  def test_chmod_before_commit
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.chmod(0o765, 'file1')
      zf.file.chmod(0o700, 'dir1')

      assert_equal(0o100765, zf.file.stat('file1').mode)
      assert_equal(0o40700, zf.file.stat('dir1').mode)
      assert(zf.file.executable?('file1'))
    end
  end

  def test_chown
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(2, zf.file.chown(123, 456, 'file1', 'dir1'))
      assert_equal(123, zf.file.stat('dir1').uid)
      assert_equal(456, zf.file.stat('dir1').gid)
      assert(zf.commit_required?)
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      %w[file1 dir1].each do |name|
        assert_equal(123, zf.file.stat(name).uid)
        assert_equal(456, zf.file.stat(name).gid)
      end
    end
  end

  def test_chown_with_nil_or_minus_one_changes_nothing
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(1, zf.file.chown(nil, nil, 'file1'))
      assert_equal(1, zf.file.chown(-1, -1, 'file1'))
      refute(zf.commit_required?)
      assert_raises(Errno::ENOENT) { zf.file.chown(nil, nil, 'no_such_file') }
    end
  end

  def test_chown_converts_ids_to_integers
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.chown(123.75, 456.0, 'file1')
      assert_same(123, zf.file.stat('file1').uid)
      assert_same(456, zf.file.stat('file1').gid)
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_same(123, zf.file.stat('file1').uid)
      assert_same(456, zf.file.stat('file1').gid)
    end
  end

  def test_chown_only_owner_or_group
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.chown(123, 456, 'file1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.chown(789, nil, 'file1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(789, zf.file.stat('file1').uid)
      assert_equal(456, zf.file.stat('file1').gid)
      zf.file.chown(-1, 321, 'file1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(789, zf.file.stat('file1').uid)
      assert_equal(321, zf.file.stat('file1').gid)
    end
  end

  def test_chown_only_owner_of_new_entry
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.open('new_file', 'w') { |f| f.write 'new' }
      zf.file.chown(123, nil, 'new_file')

      zf.add('added_file', 'test/data/file1.txt')
      zf.get_entry('added_file').unix_gid = 456
      zf.file.chown(123, nil, 'added_file')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(123, zf.file.stat('new_file').uid)
      assert_equal(0, zf.file.stat('new_file').gid)
      assert_equal(123, zf.file.stat('added_file').uid)
      assert_equal(456, zf.file.stat('added_file').gid)
    end
  end

  def test_chown_replaces_malformed_field
    ::Zip::File.open(TEST_ZIP) do |zf|
      # Conflicts with the IDs the entry already has.
      zf.get_entry('file1').extra.merge("Ux\x04\x00\x01\x00\x01\x00".b)
      zf.file.chown(123, 456, 'file1')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(123, zf.file.stat('file1').uid)
      assert_equal(456, zf.file.stat('file1').gid)
    end
  end

  def test_chown_with_ids_over_16_bits
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(RangeError) { zf.file.chown(65_536, nil, 'file1') }
      assert_raises(RangeError) { zf.file.chown(nil, 65_536, 'file1') }
      refute(zf.commit_required?)

      zf.add('added_file', 'test/data/file1.txt')
      zf.get_entry('added_file').unix_gid = 65_536
      zf.file.chown(123, nil, 'added_file')
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(123, zf.file.stat('added_file').uid)
      assert_equal(0, zf.file.stat('added_file').gid)
    end
  end

  def test_permissions_of_new_entries_before_commit
    skip('New entries are not Unix entries on Windows') if Zip::RUNNING_ON_WINDOWS

    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.file.open('new_file', 'w') { |f| f.write 'new' }
      zf.file.open('new_exe', 'w', 0o750) { |f| f.write 'new' }
      zf.dir.mkdir('new_dir')

      assert_equal(0o100644, zf.file.stat('new_file').mode)
      assert_equal(0o100750, zf.file.stat('new_exe').mode)
      assert_equal(0o40755, zf.file.stat('new_dir').mode)

      assert(zf.file.readable?('new_file'))
      assert(zf.file.writable?('new_file'))
      refute(zf.file.executable?('new_file'))
      assert(zf.file.executable?('new_exe'))
      assert(zf.file.executable?('new_dir'))
    end

    # The same modes are written to the archive.
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal(0o100644, zf.file.stat('new_file').mode)
      assert_equal(0o100750, zf.file.stat('new_exe').mode)
      assert_equal(0o40755, zf.file.stat('new_dir').mode)
    end
  end

  def do_test_delete_or_unlink(symbol)
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert(zf.file.exists?('dir2/dir21/dir221/file2221'))
      zf.file.send(symbol, 'dir2/dir21/dir221/file2221')
      assert(!zf.file.exists?('dir2/dir21/dir221/file2221'))

      assert(zf.file.exists?('dir1/file11'))
      assert(zf.file.exists?('dir1/file12'))
      zf.file.send(symbol, 'dir1/file11', 'dir1/file12')
      assert(!zf.file.exists?('dir1/file11'))
      assert(!zf.file.exists?('dir1/file12'))

      assert_raises(Errno::ENOENT) { zf.file.send(symbol, 'noSuchFile') }
      assert_raises(Errno::EISDIR) { zf.file.send(symbol, 'dir1/dir11') }
      assert_raises(Errno::EISDIR) { zf.file.send(symbol, 'dir1/dir11/') }
    end

    ::Zip::File.open(TEST_ZIP) do |zf|
      assert(!zf.file.exists?('dir2/dir21/dir221/file2221'))
      assert(!zf.file.exists?('dir1/file11'))
      assert(!zf.file.exists?('dir1/file12'))

      assert(zf.file.exists?('dir1/dir11'))
      assert(zf.file.exists?('dir1/dir11/'))
    end
  end
end
