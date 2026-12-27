# frozen_string_literal: true

module Zip
  class ExtraField::Generic # :nodoc:
    def self.register_map
      return unless const_defined?(:HEADER_ID)

      # Freeze the header ID, and set the name now, so that a non-main Ractor
      # can read them. A class that is not yet assigned to a constant has no
      # name to set.
      header_id = const_get(:HEADER_ID).freeze
      name unless to_s.start_with?('#<')
      ::Zip::ExtraField.register(header_id, self)
    end

    def self.name
      @name ||= to_s.split('::').last.downcase.to_sym
    end

    # return field [size, content] or false
    def initial_parse(binstr)
      return false unless binstr

      if binstr[0, 2] != self.class.const_get(:HEADER_ID)
        warn 'WARNING: weird extra field header ID. Skip parsing it.'
        return false
      end

      [binstr[2, 2].unpack1('v'), binstr[4..]]
    end

    # Default strategy is to suppress all extra fields if we're asked to.
    # Specific extra field types can override this if they need to be kept.
    def suppress?
      true
    end

    # Is this extra field complete and self-consistent, so that it can be
    # written to both the local and central directory headers? Specific
    # extra field types override this. The default keeps the existing
    # behaviour, of always writing a field out, for those that do not yet.
    def valid?
      true
    end

    def to_local_bin
      s = pack_for_local
      (self.class.const_get(:HEADER_ID) + [s.bytesize].pack('v')) << s
    end

    def to_c_dir_bin
      s = pack_for_c_dir
      (self.class.const_get(:HEADER_ID) + [s.bytesize].pack('v')) << s
    end

    private

    # When merging a value from another header, keep the first value seen.
    # If the other header holds a different value, the headers disagree, so
    # mark the field as malformed.
    def merge_value(current, value)
      return current if value.nil?
      return value if current.nil?

      @malformed = true if current != value
      current
    end
  end
end
