# frozen_string_literal: true

require 'tmpdir'

require_relative 'test_helper'

class ZipFileExtractAllTest < Minitest::Test
  SRC_DIR = 'test/data/generated/extract_all_src'
  ZIP_PATH = 'test/data/generated/extract_all.zip'
  DEST_DIR = 'test/data/generated/extract_all_dest'
  NO_DIRS_ZIP = 'test/data/generated/extract_all_no_dirs.zip'
  SYMLINK_ZIP = 'test/data/path_traversal/jwilk/dirsymlink.zip'
  DIR_ATTRS_ZIP = 'test/data/generated/extract_all_dir_attrs.zip'
  OUTSIDE_DIR = 'test/data/generated/extract_all_outside'
  OLD_TIME = Time.utc(2001, 2, 3, 4, 5, 6)

  def setup
    FileUtils.rm_rf(SRC_DIR)
    FileUtils.rm_rf(DEST_DIR)
    FileUtils.rm_rf(OUTSIDE_DIR)
    FileUtils.rm_f(ZIP_PATH)
    FileUtils.rm_f(NO_DIRS_ZIP)
    FileUtils.rm_f(DIR_ATTRS_ZIP)

    FileUtils.mkdir_p(::File.join(SRC_DIR, 'subdir'))
    FileUtils.mkdir_p(::File.join(SRC_DIR, 'empty_subdir'))
    ::File.write(::File.join(SRC_DIR, 'top.txt'), 'top level file')
    ::File.write(::File.join(SRC_DIR, 'subdir', 'nested.txt'), 'nested file')

    Zip::File.open(ZIP_PATH, create: true) { |zf| zf.add_recursive(SRC_DIR) }
  end

  def teardown
    Zip.reset!
  end

  def test_extract_all_round_trips_a_tree
    Zip::File.open(ZIP_PATH) { |zf| zf.extract_all(DEST_DIR) }

    assert_equal 'top level file', ::File.read(::File.join(DEST_DIR, 'top.txt'))
    assert_equal 'nested file', ::File.read(::File.join(DEST_DIR, 'subdir', 'nested.txt'))
    assert ::File.directory?(::File.join(DEST_DIR, 'empty_subdir'))
  end

  def test_extract_all_class_method
    Zip::File.extract_all(ZIP_PATH, DEST_DIR)

    assert_equal 'top level file', ::File.read(::File.join(DEST_DIR, 'top.txt'))
    assert_equal 'nested file', ::File.read(::File.join(DEST_DIR, 'subdir', 'nested.txt'))
    assert ::File.directory?(::File.join(DEST_DIR, 'empty_subdir'))
  end

  def test_extract_all_before_saving
    Zip::File.open(ZIP_PATH) do |zf|
      zf.add('added.txt', ::File.join(SRC_DIR, 'top.txt'))
      zf.get_output_stream('subdir/nested.txt') { |os| os.write('changed') }
      zf.get_output_stream('new/written.txt') { |os| os.write('written') }
      zf.extract_all(DEST_DIR)
    end

    {
      'top.txt'           => 'top level file',
      'added.txt'         => 'top level file',
      'subdir/nested.txt' => 'changed',
      'new/written.txt'   => 'written'
    }.each do |name, content|
      assert_equal content, ::File.read(::File.join(DEST_DIR, name))
    end
  end

  def test_extract_all_creates_missing_intermediate_directories
    # A hand-built archive with only file entries and nested paths - no
    # explicit directory entries at all.
    Zip::OutputStream.open(NO_DIRS_ZIP) do |out|
      out.put_next_entry('a/b/c/deep.txt')
      out.write 'deep content'
    end

    Zip::File.open(NO_DIRS_ZIP) { |zf| zf.extract_all(DEST_DIR) }

    assert_equal 'deep content', ::File.read(::File.join(DEST_DIR, 'a', 'b', 'c', 'deep.txt'))
  end

  def test_extract_all_skips_symlinks
    out = assert_output('', /WARNING: skipped symlink '.*tmp'/) do
      Zip::File.open(SYMLINK_ZIP) { |zf| zf.extract_all(DEST_DIR) }
    end
    refute_nil out

    refute ::File.symlink?(::File.join(DEST_DIR, 'tmp'))
    assert ::File.directory?(::File.join(DEST_DIR, 'tmp'))
    assert ::File.exist?(::File.join(DEST_DIR, 'tmp', 'moo'))
  end

  def test_extract_all_exists_raises_by_default
    FileUtils.mkdir_p(DEST_DIR)
    ::File.write(::File.join(DEST_DIR, 'top.txt'), 'pre-existing')

    assert_raises(Zip::DestinationExistsError) do
      Zip::File.open(ZIP_PATH) { |zf| zf.extract_all(DEST_DIR) }
    end
  end

  def test_extract_all_read_only_directory
    skip 'Unix permissions only' if Zip::RUNNING_ON_WINDOWS

    read_only = ::File.join(SRC_DIR, 'read_only')
    FileUtils.mkdir_p(read_only)
    ::File.write(::File.join(read_only, 'inside.txt'), 'inside')
    ::File.chmod(0o555, read_only)
    FileUtils.rm_f(ZIP_PATH)
    Zip::File.open(ZIP_PATH, create: true) { |zf| zf.add_recursive(SRC_DIR) }
    ::File.chmod(0o755, read_only)

    Zip::File.open(ZIP_PATH) { |zf| zf.extract_all(DEST_DIR) }

    extracted = ::File.join(DEST_DIR, 'read_only')
    assert_equal 'inside', ::File.read(::File.join(extracted, 'inside.txt'))
    assert_equal 0o555, ::File.stat(extracted).mode & 0o777
  ensure
    ::File.chmod(0o755, extracted) if extracted && ::File.directory?(extracted)
  end

  def test_extract_all_does_not_set_attributes_on_directory_outside_destination
    skip 'Unix permissions only' if Zip::RUNNING_ON_WINDOWS

    FileUtils.mkdir_p(DEST_DIR)
    victim = prepare_outside_dir
    write_dir_attrs_zip('../extract_all_outside/')

    assert_output('', /WARNING: skipped extracting '\.\.\/extract_all_outside\/'/) do
      Zip::File.open(DIR_ATTRS_ZIP) { |zf| zf.extract_all(DEST_DIR) }
    end

    assert_unchanged_dir(victim)
    assert_equal 'hello', ::File.read(::File.join(DEST_DIR, 'readme.txt'))
  end

  def test_extract_all_does_not_set_attributes_through_existing_symlink
    skip 'Unix permissions only' if Zip::RUNNING_ON_WINDOWS

    FileUtils.mkdir_p(DEST_DIR)
    victim = prepare_outside_dir
    ::File.symlink(::File.absolute_path(victim), ::File.join(DEST_DIR, 'link'))
    write_dir_attrs_zip('link/')

    Zip::File.open(DIR_ATTRS_ZIP) { |zf| zf.extract_all(DEST_DIR) }

    assert_unchanged_dir(victim)
  end

  def test_extract_all_does_not_set_attributes_on_existing_directory
    skip 'Unix permissions only' if Zip::RUNNING_ON_WINDOWS

    existing = ::File.join(DEST_DIR, 'existing')
    FileUtils.mkdir_p(existing)
    ::File.chmod(0o755, existing)
    ::File.utime(OLD_TIME, OLD_TIME, existing)
    write_dir_attrs_zip('existing/', perms: 0o700)

    Zip::File.open(DIR_ATTRS_ZIP) { |zf| zf.extract_all(DEST_DIR) }

    assert_unchanged_dir(existing)
  end

  def test_extract_all_exists_overwrite_via_block
    FileUtils.mkdir_p(DEST_DIR)
    ::File.write(::File.join(DEST_DIR, 'top.txt'), 'pre-existing')

    called = false
    Zip::File.open(ZIP_PATH) do |zf|
      zf.extract_all(DEST_DIR) do
        called = true
        true
      end
    end

    assert called
    assert_equal 'top level file', ::File.read(::File.join(DEST_DIR, 'top.txt'))
  end

  # Creating the directories for a very long path can use a lot of memory, so
  # it must be refused before any of them are created.
  def test_extract_all_with_a_path_that_is_too_long
    ['a/' * 2049, "#{'a/' * 2049}file.txt"].each do |name|
      buffer = Zip::OutputStream.write_buffer { |zos| zos.put_next_entry(name) }

      Dir.mktmpdir do |dir|
        Zip::File.open_buffer(buffer) do |zf|
          assert_raises(Errno::ENAMETOOLONG) { zf.extract_all(dir) }
        end

        assert_empty(Dir.children(dir))
      end
    end
  end

  private

  def prepare_outside_dir
    FileUtils.mkdir_p(OUTSIDE_DIR)
    ::File.chmod(0o755, OUTSIDE_DIR)
    ::File.utime(OLD_TIME, OLD_TIME, OUTSIDE_DIR)
    OUTSIDE_DIR
  end

  # An archive with a single directory entry, carrying permissions and a time
  # that differ from those of the target directory, plus a regular file.
  def write_dir_attrs_zip(dir_name, perms: 0o777)
    Zip::OutputStream.open(DIR_ATTRS_ZIP) do |zos|
      entry = Zip::Entry.new(DIR_ATTRS_ZIP, dir_name)
      entry.unix_perms = perms
      entry.time = Zip::DOSTime.new(1999, 1, 1, 0, 0, 0)
      zos.put_next_entry(entry)
      zos.put_next_entry('readme.txt')
      zos.write('hello')
    end
  end

  def assert_unchanged_dir(path)
    stat = ::File.stat(path)
    assert_equal 0o755, stat.mode & 0o7777
    assert_equal OLD_TIME, stat.mtime
  end
end
