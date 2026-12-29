# frozen_string_literal: true

require_relative '../test_helper'

class PositionedIoTest < Minitest::Test
  def setup
    @source = ::StringIO.new('0123456789')
    @io = ::Zip::PositionedIo.new(@source)
  end

  def test_read_ignores_moves_of_the_source
    assert_equal('012', @io.read(3))
    @source.seek(8)
    assert_equal('345', @io.read(3))
    assert_equal(6, @io.tell)
    @source.seek(0)
    assert_equal('6789', @io.read)
  end

  def test_seek
    @io.seek(4)
    assert_equal('45', @io.read(2))

    @source.seek(0)
    @io.seek(1, ::IO::SEEK_CUR)
    assert_equal('78', @io.read(2))

    @io.seek(-1, ::IO::SEEK_END)
    assert_equal('9', @io.read(2))
  end

  def test_eof
    refute_predicate(@io, :eof?)
    @source.seek(0, ::IO::SEEK_END)
    refute_predicate(@io, :eof?)

    @io.read
    @source.seek(0)
    assert_predicate(@io, :eof?)
    assert_nil(@io.read(1))
  end

  def test_duplicates_have_their_own_positions
    @io.read(2)
    copy = @io.dup

    assert_equal('234', copy.read(3))
    assert_equal('2', @io.read(1))
    assert_equal('5', copy.read(1))
  end

  def test_close
    @io.close
    assert_raises(::IOError) { @io.read(1) }
  end
end
