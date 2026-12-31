# frozen_string_literal: true

require_relative 'test_helper'

class NullInputStreamTest < Minitest::Test
  ZIP_WITH_DIRS = 'test/data/zipWithDirs.zip'

  def test_directories_read_as_empty
    ::Zip::File.open(ZIP_WITH_DIRS) do |zf|
      directories = zf.select(&:directory?)
      refute_empty(directories)

      directories.each do |entry|
        assert_equal('', zf.read(entry))
        assert_equal('', entry.get_input_stream.read)
        assert_equal('', entry.get_input_stream(&:read))

        # Some code compares the stream with this module to skip directories.
        assert_same(::Zip::NullInputStream, entry.get_input_stream)
      end
    end
  end

  def test_same_as_an_empty_file
    buffer = ::Zip::OutputStream.write_buffer do |zos|
      zos.put_next_entry('empty.txt')
      zos.put_next_entry('dir/')
    end

    ::Zip::File.open_buffer(buffer) do |zf|
      file = zf.get_entry('empty.txt')
      dir = zf.get_entry('dir/')

      [
        [:read], [:read, 0], [:read, 5], [:sysread], [:sysread, 5],
        [:gets], [:gets, nil], [:gets, 5], [:readlines], [:to_a],
        [:eof?], [:eof], [:pos], [:lineno], [:size], [:close]
      ].each do |call|
        expected = file.get_input_stream.public_send(*call).inspect
        assert_equal(expected, dir.get_input_stream.public_send(*call).inspect, call.first)
      end

      assert_raises(EOFError) { dir.get_input_stream.readline }
    end
  end
end
