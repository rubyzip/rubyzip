# frozen_string_literal: true

# Builds small archives in memory whose entries declare a compressed size
# that is smaller than the data they would read, so that each entry's data
# runs on into the entries after it. Every entry declares its true
# uncompressed size and CRC, and its local and central headers agree.
module CraftedArchives
  CRAFTED_DOS_DATE = 0x21 # 1980-01-01.

  # The length of a local header for a four byte name and no extra field.
  CRAFTED_HEADER_LENGTH = 34

  def crafted_local_header(name, method, crc, compressed_size, size)
    "PK\x03\x04".b +
      [20, 0, method, 0, CRAFTED_DOS_DATE, crc, compressed_size, size, name.bytesize, 0].pack('vvvvvVVVvv') +
      name.b
  end

  def crafted_central_header(name, method, crc, compressed_size, size, offset)
    "PK\x01\x02".b +
      [20, 20, 0, method, 0, CRAFTED_DOS_DATE, crc, compressed_size, size, name.bytesize,
       0, 0, 0, 0, 0, offset].pack('vvvvvvVVVvvvvvVV') + name.b
  end

  def crafted_archive(body, central_headers)
    central = central_headers.join
    count = central_headers.size
    body + central + "PK\x05\x06".b + [0, 0, count, count, central.bytesize, body.bytesize, 0].pack('vvvvVVv')
  end

  # Deflated entries, each of which declares a compressed size of 5 bytes:
  # a stored deflate block that holds the next local header. The data of
  # each entry is then the rest of the archive, up to the end of the last
  # entry's deflated payload.
  def deflated_chain(count, payload)
    block = [0, CRAFTED_HEADER_LENGTH, CRAFTED_HEADER_LENGTH ^ 0xffff].pack('Cvv')
    last = Zlib::Deflate.new(Zlib::BEST_COMPRESSION, -Zlib::MAX_WBITS).deflate(payload, Zlib::FINISH)
    sizes = Array.new(count - 1, block.bytesize) << last.bytesize

    chain(count, Zip::Entry::DEFLATED, payload, sizes) do |i|
      i == count - 1 ? last : block
    end
  end

  # Stored entries, each of which declares a compressed size of 0. The data
  # of each entry is then the rest of the archive, up to the end of the
  # payload after the last local header.
  def stored_chain(count, payload)
    chain(count, Zip::Entry::STORED, payload, Array.new(count, 0)) do |i|
      i == count - 1 ? payload : ''.b
    end
  end

  private

  # Builds the entries from the last one back, because the data of each
  # entry, and so its size and CRC, includes all of the headers after it.
  def chain(count, method, payload, compressed_sizes)
    names = (0...count).map { |i| format('%04d', i) }
    headers = Array.new(count)
    crcs = Array.new(count)
    sizes = Array.new(count)

    crc = Zlib.crc32(payload)
    size = payload.bytesize
    (count - 1).downto(0) do |i|
      crcs[i] = crc
      sizes[i] = size
      headers[i] = crafted_local_header(names[i], method, crc, compressed_sizes[i], size)
      crc = Zlib.crc32_combine(Zlib.crc32(headers[i]), crc, size)
      size += headers[i].bytesize
    end

    body = ''.b
    central = (0...count).map do |i|
      offset = body.bytesize
      body << headers[i] << yield(i)
      crafted_central_header(names[i], method, crcs[i], compressed_sizes[i], sizes[i], offset)
    end

    crafted_archive(body, central)
  end
end
