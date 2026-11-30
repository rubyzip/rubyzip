# frozen_string_literal: true

require 'securerandom'

module Zip
  module TraditionalEncryption # :nodoc:
    def initialize(password)
      @password = password
      reset_keys!
    end

    def header_bytesize
      12
    end

    def gp_flags
      0x0001 | 0x0008
    end

    # CRC-32 table, so that encrypt and decrypt can update the keys without
    # a Zlib.crc32 call and a one-byte String for each byte.
    CRC_TABLE = Array.new(256) do |n|
      8.times { n = n.odd? ? 0xedb88320 ^ (n >> 1) : n >> 1 }
      n
    end.freeze
    private_constant :CRC_TABLE

    protected

    def reset_keys!
      @key0 = 0x12345678
      @key1 = 0x23456789
      @key2 = 0x34567890
      @password.each_byte do |byte|
        update_keys(byte.chr)
      end
    end

    def update_keys(num)
      @key0 = ~Zlib.crc32(num, ~@key0)
      @key1 = (((@key1 + (@key0 & 0xff)) * 134_775_813) + 1) & 0xffffffff
      @key2 = ~Zlib.crc32((@key1 >> 24).chr, ~@key2)
    end

    def decrypt_byte
      temp = (@key2 & 0xffff) | 2
      ((temp * (temp ^ 1)) >> 8) & 0xff
    end

    # Keeps the keys in the same form that update_keys gives them.
    def store_keys(key0, key1, key2)
      @key0 = key0 - 0x100000000
      @key1 = key1
      @key2 = key2 - 0x100000000
    end
  end

  class TraditionalEncrypter < Encrypter # :nodoc:
    include TraditionalEncryption

    def header(mtime)
      [].tap do |header|
        (header_bytesize - 2).times do
          header << SecureRandom.rand(0..255)
        end
        header << (mtime.to_binary_dos_time & 0xff)
        header << (mtime.to_binary_dos_time >> 8)
      end.map { |x| encode x }.pack('C*')
    end

    def encrypt(data)
      return ''.b if data.empty?

      key0 = @key0 & 0xffffffff
      key1 = @key1
      key2 = @key2 & 0xffffffff
      result = String.new(capacity: data.bytesize, encoding: Encoding::BINARY)
      data.each_byte do |num|
        temp = (key2 & 0xffff) | 2
        result << (num ^ (((temp * (temp ^ 1)) >> 8) & 0xff))
        key0 = (key0 >> 8) ^ CRC_TABLE[(key0 ^ num) & 0xff]
        key1 = (((key1 + (key0 & 0xff)) * 134_775_813) + 1) & 0xffffffff
        key2 = (key2 >> 8) ^ CRC_TABLE[(key2 ^ (key1 >> 24)) & 0xff]
      end
      store_keys(key0, key1, key2)
      result
    end

    def data_descriptor(crc32, compressed_size, uncompressed_size)
      [0x08074b50, crc32, compressed_size, uncompressed_size].pack('VVVV')
    end

    def reset!
      reset_keys!
    end

    private

    def encode(num)
      t = decrypt_byte
      update_keys(num.chr)
      t ^ num
    end
  end

  class TraditionalDecrypter < Decrypter # :nodoc:
    include TraditionalEncryption

    def decrypt(data)
      return ''.b if data.empty?

      key0 = @key0 & 0xffffffff
      key1 = @key1
      key2 = @key2 & 0xffffffff
      result = String.new(capacity: data.bytesize, encoding: Encoding::BINARY)
      data.each_byte do |num|
        temp = (key2 & 0xffff) | 2
        byte = num ^ (((temp * (temp ^ 1)) >> 8) & 0xff)
        result << byte
        key0 = (key0 >> 8) ^ CRC_TABLE[(key0 ^ byte) & 0xff]
        key1 = (((key1 + (key0 & 0xff)) * 134_775_813) + 1) & 0xffffffff
        key2 = (key2 >> 8) ^ CRC_TABLE[(key2 ^ (key1 >> 24)) & 0xff]
      end
      store_keys(key0, key1, key2)
      result
    end

    def reset!(header)
      reset_keys!
      header.each_byte do |x|
        decode x
      end
    end

    def check_integrity!(_io); end

    private

    def decode(num)
      num ^= decrypt_byte
      update_keys(num.chr)
      num
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
