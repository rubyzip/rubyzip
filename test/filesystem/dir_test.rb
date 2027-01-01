# frozen_string_literal: true

require_relative '../test_helper'

require 'zip/filesystem'

class DirectoryTest < Minitest::Test
  TEST_ZIP = 'test/data/generated/zipWithDirs_copy.zip'
  GLOB_TEST_ZIP = 'test/data/globTest.zip'

  def setup
    FileUtils.cp('test/data/zipWithDirs.zip', TEST_ZIP)
  end

  def test_delete
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(Errno::ENOENT, 'No such file or directory - NoSuchFile.txt') do
        zf.dir.delete('NoSuchFile.txt')
      end
      assert_raises(Errno::EINVAL, 'Invalid argument - file1') do
        zf.dir.delete('file1')
      end
      assert(zf.file.exists?('dir1'))
      zf.dir.delete('dir1')
      assert(!zf.file.exists?('dir1'))
    end
  end

  def test_mkdir
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(Errno::EEXIST, 'File exists - dir1') do
        zf.dir.mkdir('file1')
      end
      assert_raises(Errno::EEXIST, 'File exists - dir1') do
        zf.dir.mkdir('dir1')
      end
      assert(!zf.file.exists?('newDir'))
      zf.dir.mkdir('newDir')
      assert(zf.file.directory?('newDir'))
      assert(!zf.file.exists?('newDir2'))
      zf.dir.mkdir('newDir2', 3485)
      assert(zf.file.directory?('newDir2'))
    end
  end

  def test_pwd_chdir_entries
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_equal('/', zf.dir.pwd)

      assert_raises(Errno::ENOENT, 'No such file or directory - no such dir') do
        zf.dir.chdir 'no such dir'
      end

      assert_raises(Errno::EINVAL, 'Invalid argument - file1') do
        zf.dir.chdir 'file1'
      end

      assert_equal(%w[dir1 dir2 file1].sort, zf.dir.entries('.').sort)
      zf.dir.chdir 'dir1'
      assert_equal('/dir1', zf.dir.pwd)
      assert_equal(%w[dir11 file11 file12], zf.dir.entries('.').sort)

      zf.dir.chdir '../dir2/dir21'
      assert_equal('/dir2/dir21', zf.dir.pwd)
      assert_equal(['dir221'].sort, zf.dir.entries('.').sort)
    end
  end

  def test_chdir_defaults_to_the_archive_root
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.dir.chdir('dir1')
      assert_equal('/', zf.dir.chdir)
      assert_equal('/', zf.dir.pwd)
    end
  end

  def test_chdir_without_a_directory_temporarily_visits_the_archive_root
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.dir.chdir('dir1')
      result = zf.dir.chdir { |name| [name, zf.dir.pwd] }
      assert_equal(['/', '/'], result)
      assert_equal('/dir1', zf.dir.pwd)
    end
  end

  def test_chdir_with_a_block
    ::Zip::File.open(TEST_ZIP) do |zf|
      result = zf.dir.chdir('dir1') do |name|
        assert_equal('dir1', name)
        assert_equal('/dir1', zf.dir.pwd)
        zf.dir.entries('.').sort
      end

      assert_equal(%w[dir11 file11 file12], result)
      assert_equal('/', zf.dir.pwd)
    end
  end

  def test_chdir_restores_the_previous_directory_when_the_block_raises
    ::Zip::File.open(TEST_ZIP) do |zf|
      zf.dir.chdir('dir1')
      assert_raises(RuntimeError) do
        zf.dir.chdir('dir11') { raise 'inside dir11' }
      end
      assert_equal('/dir1', zf.dir.pwd)
    end
  end

  def test_foreach
    ::Zip::File.open(TEST_ZIP) do |zf|
      block_called = false
      assert_raises(Errno::ENOENT, 'No such file or directory - noSuchDir') do
        zf.dir.foreach('noSuchDir') { |_e| block_called = true }
      end
      assert(!block_called)

      assert_raises(Errno::ENOTDIR, 'Not a directory - file1') do
        zf.dir.foreach('file1') { |_e| block_called = true }
      end
      assert(!block_called)

      entries = []
      assert_nil(zf.dir.foreach('.') { |e| entries << e })
      assert_equal(%w[dir1 dir2 file1].sort, entries.sort)

      entries = []
      zf.dir.foreach('dir1') { |e| entries << e }
      assert_equal(%w[dir11 file11 file12], entries.sort)
    end
  end

  def test_foreach_without_block
    ::Zip::File.open(TEST_ZIP) do |zf|
      entries = zf.dir.foreach('dir2/dir21/')
      assert_instance_of(Enumerator, entries)
      assert_equal(['dir221'], entries.to_a)
    end
  end

  def test_foreach_enumerator_validates_path_when_iterated
    ::Zip::File.open(TEST_ZIP) do |zf|
      missing = zf.dir.foreach('noSuchDir')
      assert_raises(Errno::ENOENT) { missing.to_a }

      file = zf.dir.foreach('file1')
      assert_raises(Errno::ENOTDIR) { file.to_a }
    end
  end

  def test_chroot
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(NotImplementedError) do
        zf.dir.chroot
      end
    end
  end

  def test_glob
    globbed_files = [
      'globTest/foo/bar/baz/foo.txt',
      'globTest/foo.txt',
      'globTest/food.txt'
    ]

    ::Zip::File.open(GLOB_TEST_ZIP) do |zf|
      zf.dir.glob('**/*.txt') do |f|
        assert globbed_files.include?(f.name)
      end

      zf.dir.glob('globTest/foo/**/*.txt') do |f|
        assert_equal globbed_files[0], f.name
      end

      zf.dir.chdir('globTest/foo')
      zf.dir.glob('**/*.txt') do |f|
        assert_equal globbed_files[0], f.name
      end
    end
  end

  def test_open_new
    ::Zip::File.open(TEST_ZIP) do |zf|
      assert_raises(Errno::ENOTDIR, 'Not a directory - file1') do
        zf.dir.new('file1')
      end

      assert_raises(Errno::ENOENT, 'No such file or directory - noSuchFile') do
        zf.dir.new('noSuchFile')
      end

      d = zf.dir.new('.')
      assert_equal(%w[file1 dir1 dir2].sort, d.entries.sort)
      d.close

      zf.dir.open('dir1') do |dir|
        assert_equal(%w[dir11 file11 file12].sort, dir.entries.sort)
      end
    end
  end
end
