# frozen_string_literal: true

require_relative '../test_helper'

require 'zip/ioextras'

class AbstractInputStreamTest < Minitest::Test
  # AbstractInputStream subclass that provides a read method

  TEST_LINES = [
    "Hello world#{$INPUT_RECORD_SEPARATOR}",
    "this is the second line#{$INPUT_RECORD_SEPARATOR}",
    'this is the last line'
  ].freeze
  TEST_STRING = TEST_LINES.join

  LONG_LINES = [
    "#{'x' * 48}\r\n",
    "#{'y' * 49}\r\n",
    'rest'
  ].freeze

  class TestAbstractInputStream
    include ::Zip::IOExtras::AbstractInputStream

    def initialize(string, **opts)
      super(**opts)
      @contents = string
      @read_ptr = 0
    end

    def produce_input(maxlen = 100)
      maxlen ||= @contents.length
      ret_val = @contents[@read_ptr, maxlen]
      @read_ptr += ret_val ? ret_val.length : 0
      ret_val
    end

    def input_finished?
      @contents[@read_ptr].nil?
    end
  end

  def read_without_arguments
    io = TestAbstractInputStream.new(TEST_STRING)

    result = io.read
    assert_equal(TEST_STRING, result)
    assert_equal(TEST_STRING.length, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)
    assert_predicate(io, :eof?)
    assert_equal('', io.read)
    assert_equal(TEST_STRING.length, io.pos)
  end

  def test_read_with_maxlen
    io = TestAbstractInputStream.new(TEST_STRING)

    result = io.read(5)
    assert_equal(TEST_STRING[0, 5], result)
    assert_equal(5, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)

    result = io.read(0)
    assert_equal('', result)
    assert_equal(5, io.pos)

    result = io.read(6)
    assert_equal(TEST_STRING[5, 6], result)
    assert_equal(11, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)

    result = io.read(100)
    assert_equal(TEST_STRING[11, 100], result)
    assert_equal(TEST_STRING.length, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)

    assert_predicate(io, :eof?)
    assert_nil(io.read(1))
    assert_equal('', io.read(0))
    assert_equal(TEST_STRING.length, io.pos)
  end

  def test_read_with_outstring
    io = TestAbstractInputStream.new(TEST_STRING)

    out_string = +''
    result = io.read(5, out_string)
    assert_equal(TEST_STRING[0, 5], result)
    assert_equal(TEST_STRING[0, 5], out_string)
    assert_same(result, out_string)
    assert_equal(5, io.pos)
    assert_equal(Encoding::UTF_8, result.encoding)

    result = io.read(6, out_string)
    assert_equal(TEST_STRING[5, 6], result)
    assert_equal(TEST_STRING[5, 6], out_string)
    assert_same(result, out_string)
    assert_equal(11, io.pos)
    assert_equal(Encoding::UTF_8, result.encoding)

    out_string = +''.b
    result = io.read(6, out_string)
    assert_equal(TEST_STRING[11, 6], result)
    assert_equal(TEST_STRING[11, 6], out_string)
    assert_same(result, out_string)
    assert_equal(17, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)

    result = io.read(nil, out_string)
    assert_equal(TEST_STRING[17..], result)
    assert_equal(TEST_STRING[17..], out_string)
    assert_same(result, out_string)
    assert_equal(TEST_STRING.length, io.pos)
    assert_equal(Encoding::ASCII_8BIT, result.encoding)
  end

  def test_read_with_outstring_at_eof
    io = TestAbstractInputStream.new(TEST_STRING)
    io.read

    out_string = +'stale'
    assert_nil(io.read(5, out_string))
    assert_equal('', out_string)

    out_string = +'stale'
    result = io.read(nil, out_string)
    assert_equal('', out_string)
    assert_same(out_string, result)
  end

  def test_read_with_utf8_encoding
    io = TestAbstractInputStream.new(TEST_STRING, internal_encoding: Encoding::UTF_8)
    assert_equal(Encoding::UTF_8, io.read&.encoding)
  end

  def test_read_with_encoding_and_outstring
    io = TestAbstractInputStream.new(TEST_STRING, internal_encoding: Encoding::UTF_8)
    out_string = +''.b
    assert_equal(io.read(5, out_string).encoding, Encoding::BINARY)
  end

  def test_gets
    io = line_tests

    # gets should return nil if we're already at the end of the stream.
    assert_nil(io.gets)
    assert_equal(3, io.lineno)
  end

  def test_default_separator_is_input_record_separator
    # Setting `$/` is deprecated, but still changes the default separator.
    deprecated = Warning[:deprecated]
    Warning[:deprecated] = false
    original = $INPUT_RECORD_SEPARATOR
    $INPUT_RECORD_SEPARATOR = ';'

    assert_equal('a;', TestAbstractInputStream.new('a;b;;c').gets)
    assert_equal('a;b;;', TestAbstractInputStream.new('a;b;;c').gets(''))
    assert_equal('a;', TestAbstractInputStream.new('a;b;;c').gets(8))
    assert_equal('a;', TestAbstractInputStream.new('a;b;;c').readline)
    assert_equal(%w[a; b; ; c], TestAbstractInputStream.new('a;b;;c').readlines)
    assert_equal(%w[a; b; ; c], TestAbstractInputStream.new('a;b;;c').each_line.to_a)
  ensure
    $INPUT_RECORD_SEPARATOR = original
    Warning[:deprecated] = deprecated
  end

  def test_gets_with_nil_separator
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_STRING, io.gets(nil))
    assert_equal(1, io.lineno)
    assert_equal(TEST_STRING.length, io.pos)
    assert_predicate(io, :eof?)
    assert_nil(io.gets(nil))
    assert_equal(1, io.lineno)
  end

  def test_gets_with_empty_string_separator
    paragraphs = TEST_LINES.join($INPUT_RECORD_SEPARATOR)
    io = TestAbstractInputStream.new(paragraphs)

    assert_equal("#{TEST_LINES[0]}#{$INPUT_RECORD_SEPARATOR}", io.gets(''))
    assert_equal(1, io.lineno)
    assert_equal(TEST_LINES[0].length + $INPUT_RECORD_SEPARATOR.length, io.pos)

    assert_equal("#{TEST_LINES[1]}#{$INPUT_RECORD_SEPARATOR}", io.gets(''))
    assert_equal(2, io.lineno)
    length = TEST_LINES[0].length + TEST_LINES[1].length + ($INPUT_RECORD_SEPARATOR.length * 2)
    assert_equal(length, io.pos)

    assert_equal(TEST_LINES[2], io.gets(''))
    assert_equal(3, io.lineno)
    assert_equal(paragraphs.length, io.pos)

    assert_predicate(io, :eof?)
    assert_nil(io.gets(''))
  end

  def test_gets_with_chomp
    line_tests_with_chomp
  end

  def test_gets_with_nil_separator_and_chomp
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_STRING, io.gets(nil, chomp: true))
  end

  def test_gets_multi_char_seperator
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal('Hell', io.gets('ll'))
    assert_equal("o world#{$INPUT_RECORD_SEPARATOR}this is the second l", io.gets('d l'))
  end

  def test_gets_multi_char_seperator_and_chomp
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal('He', io.gets('ll', chomp: true))
    assert_equal("o world#{$INPUT_RECORD_SEPARATOR}this is the secon", io.gets('d l', chomp: true))
  end

  def test_gets_multi_char_seperator_split
    io = TestAbstractInputStream.new(LONG_LINES.join)
    assert_equal(LONG_LINES[0], io.gets("\r\n"))
    assert_equal(LONG_LINES[1], io.gets("\r\n"))
    assert_equal(LONG_LINES[2], io.gets("\r\n"))
  end

  def test_gets_with_sep_and_limit
    io = TestAbstractInputStream.new(LONG_LINES.join)
    assert_equal('x', io.gets("\r\n", 1))
    assert_equal("#{'x' * 47}\r", io.gets("\r\n", 48))
    assert_equal("\n", io.gets(nil, 1))
    assert_equal('yy', io.gets(nil, 2))
  end

  def test_gets_with_limit
    io = line_tests_with_limit

    assert_predicate(io, :eof?)
    assert_nil(io.gets(8))
  end

  def test_gets_with_utf8_encoding
    io = TestAbstractInputStream.new(TEST_STRING, internal_encoding: Encoding::UTF_8)
    assert_equal(io.gets&.encoding, Encoding::UTF_8)
  end

  def test_each
    io = TestAbstractInputStream.new(TEST_STRING)

    io.each_with_index do |line, index|
      assert_equal(TEST_LINES[index], line)
    end

    assert_predicate(io, :eof?)
    assert_equal(3, io.lineno)
  end

  def test_each_with_nil_separator
    io = TestAbstractInputStream.new(TEST_STRING)

    io.each(nil) do |line|
      assert_equal(TEST_STRING, line)
    end

    assert_predicate(io, :eof?)
    assert_equal(1, io.lineno)
  end

  def test_each_returns_an_enumerator
    io = TestAbstractInputStream.new(TEST_STRING)

    enum = io.each
    assert_instance_of(Enumerator, enum)

    enum.with_index do |line, index|
      assert_equal(TEST_LINES[index], line)
    end

    assert_predicate(io, :eof?)
    assert_equal(3, io.lineno)
  end

  def test_each_with_chomp
    io = TestAbstractInputStream.new(TEST_STRING)

    io.each(chomp: true).with_index do |line, index|
      assert_equal(TEST_LINES[index].chomp, line)
    end

    assert_predicate(io, :eof?)
    assert_equal(3, io.lineno)
  end

  def test_each_with_limit
    io = TestAbstractInputStream.new(TEST_STRING)
    expected_chunks = [
      'Hello wo', "rld\n", 'this is ', 'the seco',
      "nd line\n", 'this is ', 'the last', ' line'
    ]

    io.each_with_index(8) do |chunk, index|
      assert_equal(expected_chunks[index], chunk)
    end

    assert_predicate(io, :eof?)
    assert_equal(expected_chunks.length, io.lineno)
  end

  def test_each_at_eof
    io = TestAbstractInputStream.new(TEST_STRING)
    io.read
    assert_predicate(io, :eof?)

    io.each do |line|
      flunk "Should not yield any lines at EOF, but yielded #{line.inspect}"
    end
  end

  def test_readlines
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_LINES, io.readlines)
    assert_predicate(io, :eof?)
    assert_equal(3, io.lineno)

    # readlines should return an empty array if we're already at the end of the stream.
    assert_equal([], io.readlines)
    assert_equal(3, io.lineno)
  end

  def test_readlines_with_utf8_encoding
    io = TestAbstractInputStream.new(TEST_STRING, internal_encoding: Encoding::UTF_8)
    lines = io.readlines
    assert_equal(TEST_LINES, lines)
    lines.each do |line|
      assert_equal(Encoding::UTF_8, line.encoding)
    end
  end

  def test_readlines_with_nil_separator
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal([TEST_STRING], io.readlines(nil))
    assert_predicate(io, :eof?)
    assert_equal(1, io.lineno)
  end

  def test_readlines_with_chomp
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_LINES.map(&:chomp), io.readlines(chomp: true))
    assert_predicate(io, :eof?)
    assert_equal(3, io.lineno)
  end

  def test_readlines_with_limit
    io = TestAbstractInputStream.new(TEST_STRING)
    expected_chunks = [
      'Hello wo', "rld\n", 'this is ', 'the seco',
      "nd line\n", 'this is ', 'the last', ' line'
    ]

    assert_equal(expected_chunks, io.readlines(8))
    assert_predicate(io, :eof?)
    assert_equal(expected_chunks.length, io.lineno)
  end

  def test_readlines_and_each_with_zero_limit
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_raises(ArgumentError) { io.readlines(0) }
    assert_raises(ArgumentError) { io.readlines($INPUT_RECORD_SEPARATOR, 0) }
    assert_raises(ArgumentError) { io.each_line(0) { nil } }
    assert_equal(0, io.pos)
  end

  def test_readline
    io = line_tests(method_name: :readline)

    # readline should raise EOFError if we're already at the end of the stream.
    assert_raises(EOFError) { io.readline }
    assert_equal(3, io.lineno)
  end

  def test_readline_with_chomp
    line_tests_with_chomp(method_name: :readline)
  end

  def test_readline_with_limit
    io = line_tests_with_limit(method_name: :readline)

    assert_predicate(io, :eof?)
    assert_raises(EOFError) { io.readline(8) }
  end

  def test_readline_with_utf8_encoding
    io = TestAbstractInputStream.new(TEST_STRING, internal_encoding: Encoding::UTF_8)
    assert_equal(io.readline.encoding, Encoding::UTF_8)
  end

  def test_set_encoding
    io = TestAbstractInputStream.new(TEST_STRING)
    assert_equal(Encoding::ASCII_8BIT, io.read(1).encoding)
    io.set_encoding(Encoding::ASCII_8BIT, Encoding::UTF_8)
    assert_equal(Encoding::UTF_8, io.read(1).encoding)
    assert_equal(Encoding::UTF_8, io.gets&.encoding)
  end

  def test_gets_read_ungetc_flush_with_cursor_across_chunks
    lines = Array.new(40) { |i| "row-#{i},value-#{i}\n" }
    io = TestAbstractInputStream.new(lines.join)

    # Consume several lines inside the first 100-byte chunk so the internal cursor is non-zero
    assert_equal(lines[0], io.gets)
    assert_equal(lines[1], io.gets)
    assert_equal(2, io.lineno)
    assert_equal(lines[0].bytesize + lines[1].bytesize, io.pos)

    # Partial read within the buffered chunk
    prefix = lines[2][0, 4]
    assert_equal(prefix, io.read(4))
    assert_equal(lines[2][4..], io.gets)
    assert_equal(3, io.lineno)

    # ungetc while cursor is non-zero
    io.ungetc('Z'.ord)
    assert_equal("Z#{lines[3]}", io.gets)

    # Read spanning across chunk boundary (>100 bytes) while cursor is non-zero
    spanning = lines[4..12].join
    assert_equal(spanning, io.read(spanning.bytesize))

    # Consume lines spanning multiple chunks with chomp
    rest = []
    rest << io.gets(chomp: true) until io.eof?
    assert_equal(lines[13..].map(&:chomp), rest)
    assert_predicate(io, :eof?)
    assert_nil(io.gets)
  end

  def test_flush_after_partial_gets
    io = TestAbstractInputStream.new("first\nsecond\nthird\n")
    assert_equal("first\n", io.gets)
    assert_equal("second\nthird\n", io.flush)
    assert_predicate(io, :eof?)
    assert_equal('', io.flush)
  end

  def test_gets_utf8_separator_after_consuming_non_ascii_binary_bytes
    io = TestAbstractInputStream.new("é\nascii".b)
    assert_equal("é\n".b, io.gets)
    assert_equal('ascii'.b, io.gets('§'))
  end

  def test_gets_and_read_with_multibyte_utf8_producer
    io = TestAbstractInputStream.new("a\né")
    assert_equal("a\n".b, io.gets)
    assert_equal('é'.b, io.gets)
    assert_equal(4, io.pos)

    chunked_io = Class.new(TestAbstractInputStream) do
      def produce_input(maxlen = 3)
        super(maxlen || 3)
      end
    end.new("a\néX")
    assert_equal("a\n".b, chunked_io.gets)
    assert_equal('é'.b, chunked_io.read(2))
  end

  def test_read_negative_length_does_not_corrupt_cursor
    io = TestAbstractInputStream.new("a\nbc\n")
    assert_equal("a\n".b, io.gets)
    assert_equal('', io.read(-1))
    assert_raises(RangeError) { io.read(-(2**80)) }
    assert_equal("bc\n".b, io.read)
  end

  def test_failed_read_concatenation_preserves_buffered_data
    io = TestAbstractInputStream.new('é')
    io.ungetc(255)
    assert_raises(Encoding::CompatibilityError) { io.read(2) }
    assert_equal("\xFF".b, io.read(1))
  end

  private

  def line_tests(method_name: :gets)
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_LINES[0], io.send(method_name))
    assert_equal(1, io.lineno)
    assert_equal(TEST_LINES[0].length, io.pos)
    assert_equal(TEST_LINES[1], io.send(method_name))
    assert_equal(2, io.lineno)
    assert_equal(TEST_LINES[2], io.send(method_name))
    assert_equal(3, io.lineno)
    assert_predicate(io, :eof?)

    io
  end

  def line_tests_with_chomp(method_name: :gets)
    io = TestAbstractInputStream.new(TEST_STRING)

    assert_equal(TEST_LINES[0].chomp, io.send(method_name, chomp: true))
    assert_equal(TEST_LINES[1].chomp, io.send(method_name, chomp: true))
    assert_equal(TEST_LINES[2], io.send(method_name, chomp: true))
  end

  def line_tests_with_limit(method_name: :gets)
    io = TestAbstractInputStream.new(TEST_STRING)

    [
      'Hello wo', "rld\n", 'this is ', 'the seco',
      "nd line\n", 'this is ', 'the last', ' line'
    ].each do |chunk|
      assert_equal(chunk, io.send(method_name, 8))
    end

    io
  end
end
