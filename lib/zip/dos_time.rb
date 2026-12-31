# frozen_string_literal: true

require 'rubygems'

module Zip
  class DOSTime < Time # :nodoc:all
    # MS-DOS File Date and Time format as used in Interrupt 21H Function 57H:

    # Register CX, the Time:
    # Bits 0-4  2 second increments (0-29)
    # Bits 5-10 minutes (0-59)
    # bits 11-15 hours (0-24)

    # Register DX, the Date:
    # Bits 0-4 day (1-31)
    # bits 5-8 month (1-12)
    # bits 9-15 year (four digit year minus 1980)

    # The MS-DOS date field is seven bits of "year minus 1980", so only
    # 1980-01-01 00:00:00 through 2107-12-31 23:59:58 can be represented.
    # Times outside that are clamped rather than allowed to wrap: the real
    # time is still carried in the universal time (UT) extra field, but the
    # DOS fields have to stay in range for readers that only look at those.
    DOS_EPOCH_YEAR = 1980
    DOS_MAX_YEAR = 2107
    DOS_MIN_DATE = 0x0021 # 1980-01-01
    DOS_MAX_DATE = 0xff9f # 2107-12-31
    DOS_MIN_TIME = 0x0000 # 00:00:00
    DOS_MAX_TIME = 0xbf7d # 23:59:58

    attr_writer :absolute_time # :nodoc:

    def absolute_time?
      # If absolute time is not set, we can assume it is an absolute time
      # because times do have timezone information by default.
      @absolute_time.nil? || @absolute_time
    end

    def to_binary_dos_time
      return DOS_MIN_TIME if year < DOS_EPOCH_YEAR
      return DOS_MAX_TIME if year > DOS_MAX_YEAR

      (sec / 2) +
        (min << 5) +
        (hour << 11)
    end

    def to_binary_dos_date
      return DOS_MIN_DATE if year < DOS_EPOCH_YEAR
      return DOS_MAX_DATE if year > DOS_MAX_YEAR

      day +
        (month << 5) +
        ((year - DOS_EPOCH_YEAR) << 9)
    end

    # Deprecated. Remove for version 4.
    def dos_equals(other) # rubocop:disable Naming/PredicateMethod
      warn 'Zip::DOSTime#dos_equals is deprecated. Use `==` instead.'
      self == other
    end

    # Dos time is only stored with two seconds accuracy.
    def <=>(other)
      return unless other.kind_of?(Time)

      (to_i / 2) <=> (other.to_i / 2)
    end

    # Create a DOSTime instance from a vanilla Time instance.
    def self.from_time(time)
      # Keep the UTC offset, so that this is still the same instant when the time is not local.
      offset = time.utc_offset if time.respond_to?(:utc_offset)
      new(time.year, time.month, time.day, time.hour, time.min, time.sec, offset)
    end

    # The fields are wide enough to hold values that are not valid
    # dates or times (a zero date is written by some archivers, and
    # the month, day, hour and minute fields can all exceed their
    # ranges).
    def self.valid_binary_dos_format?(bin_dos_date, bin_dos_time)
      year, month, day, hour, minute, second = dos_fields(bin_dos_date, bin_dos_time)
      month.between?(1, 12) && day.between?(1, days_in_month(year, month)) &&
        hour <= 23 && minute <= 59 && second <= 58
    end

    def self.parse_binary_dos_format(bin_dos_date, bin_dos_time)
      # Clamp each field into range, as the writers above do, rather
      # than raising ArgumentError for the whole archive; a universal
      # time extra field, when present, still carries the real time.
      # Callers that want to report an out-of-range date (see
      # Zip.warn_invalid_date) can check valid_binary_dos_format?.
      year, month, day, hour, minute, second = dos_fields(bin_dos_date, bin_dos_time)
      month = month.clamp(1, 12)
      day = day.clamp(1, days_in_month(year, month))

      time = local(year, month, day, [hour, 23].min, [minute, 59].min, [second, 58].min)
      time.absolute_time = false
      time
    end

    def self.dos_fields(bin_dos_date, bin_dos_time)
      [((0b1111111000000000 & bin_dos_date) >> 9) + DOS_EPOCH_YEAR,
       (0b111100000 & bin_dos_date) >> 5,
       0b11111 & bin_dos_date,
       (0b1111100000000000 & bin_dos_time) >> 11,
       (0b11111100000 & bin_dos_time) >> 5,
       2 * (0b11111 & bin_dos_time)]
    end
    private_class_method :dos_fields

    def self.days_in_month(year, month)
      case month
      when 2
        (year % 4).zero? && (!(year % 100).zero? || (year % 400).zero?) ? 29 : 28
      when 4, 6, 9, 11
        30
      else
        31
      end
    end
    private_class_method :days_in_month
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
