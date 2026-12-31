# frozen_string_literal: true

require 'fileutils'
require 'forwardable'

require_relative 'file_split'

module Zip
  # Zip::File is modeled after java.util.zip.ZipFile from the Java SDK.
  # The most important methods are those for accessing information about
  # the entries in
  # the archive and methods such as `get_input_stream` and
  # `get_output_stream` for reading from and writing entries to the
  # archive. The class includes a few convenience methods such as
  # `extract` for extracting entries to the filesystem, `extract_all` for
  # extracting every entry, `add_recursive` for adding the contents of a
  # directory tree, and `remove`, `replace`, `rename` and `mkdir` for
  # making simple modifications to the archive.
  #
  # Modifications to a zip archive are not committed until `commit` or
  # `close` is called. The method `open` accepts a block following
  # the pattern from ::File.open offering a simple way to
  # automatically close the archive when the block returns.
  #
  # The following example opens zip archive `my.zip`
  # (creating it if it doesn't exist) and adds an entry
  # `first.txt` and a directory entry `a_dir`
  # to it.
  #
  # ```
  # require 'zip'
  #
  # Zip::File.open('my.zip', create: true) do |zipfile|
  #   zipfile.get_output_stream('first.txt') { |f| f.puts 'Hello from Zip::File' }
  #   zipfile.mkdir('a_dir')
  # end
  # ```
  #
  # The next example reopens `my.zip`, writes the contents of
  # `first.txt` to standard out and deletes the entry from
  # the archive.
  #
  # ```
  # require 'zip'
  #
  # Zip::File.open('my.zip', create: true) do |zipfile|
  #   puts zipfile.read('first.txt')
  #   zipfile.remove('first.txt')
  # end
  #
  # Zip::FileSystem offers an alternative API that emulates ruby's
  # interface for accessing the filesystem, ie. the ::File and ::Dir classes.
  class File
    include Enumerable
    extend Forwardable
    extend FileSplit

    IO_METHODS = [:tell, :seek, :read, :eof, :close].freeze # :nodoc:

    # The name of this zip archive.
    attr_reader :name

    # default -> false.
    attr_accessor :restore_ownership

    # default -> true.
    attr_accessor :restore_permissions

    # default -> true.
    attr_accessor :restore_times

    def_delegators :@cdir, :comment, :comment=, :each, :entries, :glob, :size

    # Opens a zip archive. Pass create: true to create
    # a new archive if it doesn't exist already.
    #
    # Raises InvalidEntryError if the central directory holds an entry that
    # cannot be read, such as one with an unsupported AES encryption strength,
    # different AES extra fields in its local and central directory headers,
    # or a Zip64 extra field that is missing a size or offset.
    #
    # Raises Error if two or more entries in the central directory share or
    # overlap the same local header or data.
    #
    # Raises Error if the entries do not exactly fill the central directory, as
    # some would be missed. This includes archives that have had data added in
    # front of them without their offsets being adjusted to match.
    def initialize(path_or_io, create: false, buffer: false,
                   restore_ownership: DEFAULT_RESTORE_OPTIONS[:restore_ownership],
                   restore_permissions: DEFAULT_RESTORE_OPTIONS[:restore_permissions],
                   restore_times: DEFAULT_RESTORE_OPTIONS[:restore_times],
                   compression_level: ::Zip.default_compression,
                   suppress_extra_fields: false)
      super()

      @name    = path_or_io.respond_to?(:path) ? path_or_io.path : path_or_io
      @create  = create ? true : false # allow any truthy value to mean true

      initialize_cdir(path_or_io, buffer: buffer)

      @restore_ownership     = restore_ownership
      @restore_permissions   = restore_permissions
      @restore_times         = restore_times
      @compression_level     = compression_level
      @suppress_extra_fields = suppress_extra_fields
    end

    class << self
      # Similar to ::new. If a block is passed the Zip::File object is passed
      # to the block and is automatically closed afterwards, just as with
      # ruby's builtin File::open method.
      def open(file_name, create: false,
               restore_ownership: DEFAULT_RESTORE_OPTIONS[:restore_ownership],
               restore_permissions: DEFAULT_RESTORE_OPTIONS[:restore_permissions],
               restore_times: DEFAULT_RESTORE_OPTIONS[:restore_times],
               compression_level: ::Zip.default_compression,
               suppress_extra_fields: false)
        zf = ::Zip::File.new(file_name, create:                create,
                                        restore_ownership:     restore_ownership,
                                        restore_permissions:   restore_permissions,
                                        restore_times:         restore_times,
                                        compression_level:     compression_level,
                                        suppress_extra_fields: suppress_extra_fields)

        return zf unless block_given?

        begin
          yield zf
        ensure
          zf.close
        end
      end

      # Like #open, but reads zip archive contents from a String or open IO
      # stream, and outputs data to a buffer.
      # (This can be used to extract data from a
      # downloaded zip archive without first saving it to disk.)
      #
      # Entries can be read in any order, and more than one at a time. See
      # Entry#get_input_stream for when they can be read in different threads.
      def open_buffer(io = ::StringIO.new, create: false,
                      restore_ownership: DEFAULT_RESTORE_OPTIONS[:restore_ownership],
                      restore_permissions: DEFAULT_RESTORE_OPTIONS[:restore_permissions],
                      restore_times: DEFAULT_RESTORE_OPTIONS[:restore_times],
                      compression_level: ::Zip.default_compression,
                      suppress_extra_fields: false)
        unless IO_METHODS.map { |method| io.respond_to?(method) }.all? || io.kind_of?(String)
          raise 'Zip::File.open_buffer expects a String or IO-like argument' \
                "(responds to #{IO_METHODS.join(', ')}). Found: #{io.class}"
        end

        io = ::StringIO.new(io) if io.kind_of?(::String)

        zf = ::Zip::File.new(io, create: create, buffer: true,
                                 restore_ownership:     restore_ownership,
                                 restore_permissions:   restore_permissions,
                                 restore_times:         restore_times,
                                 compression_level:     compression_level,
                                 suppress_extra_fields: suppress_extra_fields)

        return zf unless block_given?

        yield zf

        begin
          zf.write_buffer(io)
        rescue IOError => e
          raise unless e.message == 'not opened for writing'
        end
      end

      # Iterates over the contents of the ZipFile. This is more efficient
      # than using a ZipInputStream since this methods simply iterates
      # through the entries in the central directory structure in the archive
      # whereas ZipInputStream jumps through the entire archive accessing the
      # local entry headers (which contain the same information as the
      # central directory).
      def foreach(zip_file_name, &block)
        ::Zip::File.open(zip_file_name) do |zip_file|
          zip_file.each(&block)
        end
      end

      # Count the entries in a zip archive without reading the whole set of
      # entry data into memory.
      def count_entries(path_or_io)
        cdir = ::Zip::CentralDirectory.new

        if path_or_io.kind_of?(String)
          ::File.open(path_or_io, 'rb') do |f|
            cdir.count_entries(f)
          end
        else
          cdir.count_entries(path_or_io)
        end
      end

      # Recursively adds the contents of `src_dir` to the new archive
      # `zip_file_name`, nested under `prefix` if given (the archive root
      # otherwise). `src_dir` itself is not added, only its contents.
      #
      # Symlinks are ignored (skipped, with a warning) rather than followed
      # or added, to avoid the security issues they can pose. `max_depth`
      # limits how many directory levels below `src_dir` are walked; anything
      # deeper is skipped, also with a warning (default: 16).
      def add_recursive(zip_file_name, src_dir, prefix: '', max_depth: 16, &continue_on_exists_proc)
        Zip::File.open(zip_file_name, create: true) do |zf|
          zf.add_recursive(src_dir, prefix: prefix, max_depth: max_depth, &continue_on_exists_proc)
        end
      end

      # Extracts every entry in the zip archive `zip_file_name` into
      # `destination_directory`, preserving the archive's directory structure.
      def extract_all(zip_file_name, destination_directory = '.', &block)
        Zip::File.open(zip_file_name) do |zf|
          zf.extract_all(destination_directory, &block)
        end
      end
    end

    # Returns an input stream to the specified entry. If a block is passed
    # the stream object is passed to the block and the stream is automatically
    # closed afterwards just as with ruby's builtin File.open method.
    #
    # If +entry+ is a name (rather than a Zip::Entry) and
    # Zip.allow_duplicate_entry_names is on and more than one entry shares
    # that name, the first matching entry is used. Pass the specific
    # Zip::Entry (e.g. from #find_entry) to target a particular duplicate.
    #
    # Unless Zip.validate_entry_sizes is false, reading from the stream raises
    # EntrySizeError if the entry holds more data than its declared size.
    def get_input_stream(entry, &a_proc)
      target = entry.kind_of?(Entry) ? entry : get_entry(entry)
      target = target.first if target.kind_of?(Array)
      target.get_input_stream(&a_proc)
    end

    # Returns an output stream to the specified entry. If entry is not an instance
    # of Zip::Entry, a new Zip::Entry will be initialized using the arguments
    # specified. If a block is passed the stream object is passed to the block and
    # the stream is automatically closed afterwards just as with ruby's builtin
    # File.open method.
    #
    # If an entry with the same name already exists, it is replaced (as with
    # ::File.open(path, 'w')), regardless of Zip.allow_duplicate_entry_names.
    def get_output_stream(entry, permissions: nil, comment: nil,
                          extra: nil, compressed_size: nil, crc: nil,
                          compression_method: nil, compression_level: nil,
                          size: nil, time: nil, &a_proc)
      new_entry =
        if entry.kind_of?(Entry)
          entry
        else
          Entry.new(
            @name, entry.to_s, comment: comment, extra: extra,
            compressed_size: compressed_size, crc: crc, size: size,
            compression_method: compression_method,
            compression_level: compression_level, time: time
          )
        end
      if new_entry.directory?
        raise ArgumentError,
              "cannot open stream to directory entry - '#{new_entry}'"
      end

      # Always replace any existing entry (or entries) with this name, so
      # there's exactly one entry under this name afterwards, regardless of
      # Zip.allow_duplicate_entry_names.
      remove(new_entry.name) if @cdir.include?(new_entry.name)
      new_entry.unix_perms = permissions
      zip_streamable_entry = StreamableStream.new(new_entry)
      @cdir << zip_streamable_entry
      zip_streamable_entry.get_output_stream(&a_proc)
    end

    # Returns the name of the zip archive
    def to_s
      @name
    end

    # Returns a string containing the contents of the specified entry.
    #
    # Unless Zip.validate_entry_sizes is false, raises EntrySizeError if the
    # entry holds more data than its declared size.
    #
    # Raises DecompressionError or Error if the entry's data does not fit
    # within its declared compressed size, EntryCRCError if it does not match
    # the entry's CRC-32, and InvalidEntryError if its headers disagree about
    # its compression method or whether it is encrypted, as
    # Entry#get_input_stream does.
    def read(entry)
      get_input_stream(entry, &:read)
    end

    # Convenience method for adding the contents of a file to the archive
    def add(entry, src_path, &continue_on_exists_proc)
      continue_on_exists_proc ||= proc { ::Zip.continue_on_exists_proc }
      check_entry_exists(entry, continue_on_exists_proc, 'add')
      new_entry = if entry.kind_of?(::Zip::Entry)
                    entry
                  else
                    ::Zip::Entry.new(
                      @name, entry.to_s,
                      compression_level: @compression_level
                    )
                  end
      new_entry.gather_fileinfo_from_srcpath(src_path)
      @cdir << new_entry
    end

    # Convenience method for adding the contents of a file to the archive
    # in Stored format (uncompressed)
    def add_stored(entry, src_path, &continue_on_exists_proc)
      entry = ::Zip::Entry.new(
        @name, entry.to_s, compression_method: ::Zip::Entry::STORED
      )
      add(entry, src_path, &continue_on_exists_proc)
    end

    # Recursively adds the contents of `src_dir` to the archive, nested
    # under `prefix` if given (the archive root otherwise). `src_dir`
    # itself is not added, only its contents.
    #
    # Symlinks are ignored (skipped, with a warning) rather than followed
    # or added, to avoid the security issues they can pose. `max_depth`
    # limits how many directory levels below `src_dir` are walked; anything
    # deeper is skipped, also with a warning (default: 16).
    def add_recursive(src_dir, prefix: '', max_depth: 16, &continue_on_exists_proc)
      raise Errno::ENOENT, src_dir unless ::File.directory?(src_dir)
      raise ArgumentError, 'max_depth must be at least 1' if max_depth < 1

      prefix = prefix.to_s
      prefix += '/' unless prefix.empty? || prefix.end_with?('/')

      add_recursive_dir(prefix, src_dir, 1, max_depth, continue_on_exists_proc)
      self
    end

    # Removes the specified entry. If +entry+ is a name (rather than a
    # Zip::Entry) and Zip.allow_duplicate_entry_names is on, every entry
    # matching that name is removed. Pass the specific Zip::Entry to remove
    # only that one.
    def remove(entry)
      if entry.kind_of?(Entry)
        @cdir.delete(entry)
      elsif Zip.allow_duplicate_entry_names
        get_entry(entry).each { |e| @cdir.delete(e) }
      else
        @cdir.delete(get_entry(entry))
      end
    end

    # Renames the specified entry. If +entry+ is a name (rather than a
    # Zip::Entry) and Zip.allow_duplicate_entry_names is on, every entry
    # matching that name is renamed. Pass the specific Zip::Entry to rename
    # only that one. The new name of a directory entry always ends in a slash,
    # which is added if it is missing.
    def rename(entry, new_name, &continue_on_exists_proc)
      found_entries = resolve_entries(entry)
      check_entry_exists(new_name, continue_on_exists_proc, 'rename')
      found_entries.each do |found_entry|
        @cdir.delete(found_entry)
        found_entry.name =
          if found_entry.directory? && !new_name.end_with?('/')
            "#{new_name}/"
          else
            new_name
          end
        @cdir << found_entry
      end
    end

    # Replaces the specified entry with the contents of src_path (from
    # the file system).
    def replace(entry, src_path)
      check_file(src_path)
      remove(entry)
      add(entry, src_path)
    end

    # Extracts `entry` to a file at `entry_path`, with `destination_directory`
    # as the base location in the filesystem.
    #
    # NB: The caller is responsible for making sure `destination_directory` is
    # safe, if it is passed.
    #
    # Raises Errno::ENAMETOOLONG if `entry_path`, which defaults to the name of
    # the entry, is longer than 4,096 bytes.
    #
    # If +entry+ is a name (rather than a Zip::Entry) and
    # Zip.allow_duplicate_entry_names is on and more than one entry shares
    # that name, the first matching entry is used (a filesystem destination
    # can't represent more than one entry's content). Pass the specific
    # Zip::Entry to target a particular duplicate.
    def extract(entry, entry_path = nil, destination_directory: '.', &block)
      block ||= proc { Zip.on_exists_proc }
      found_entry = entry.kind_of?(Entry) ? entry : get_entry(entry)
      found_entry = found_entry.first if found_entry.kind_of?(Array)
      apply_restore_options(found_entry)
      entry_path ||= found_entry.name
      found_entry.extract(entry_path, destination_directory: destination_directory, &block)
    end

    # Extracts every entry in the archive into `destination_directory`,
    # preserving the archive's directory structure.
    #
    # Symlink entries are ignored (skipped, with a warning) rather than
    # extracted. See `Entry#extract` for the path-safety checks applied to
    # every other entry.
    #
    # Raises Errno::ENAMETOOLONG on reaching an entry whose name is longer than
    # 4,096 bytes. Entries that were extracted before it are left in place.
    #
    # NB: The caller is responsible for making sure `destination_directory` is
    # safe, if it is passed.
    def extract_all(destination_directory = '.', &block)
      # Partition the entries into directories and non-directories, so that
      # directories are created first.
      dirs, others = entries.partition(&:directory?)
      created_dirs = []

      (dirs + others).each do |entry|
        if entry.symlink?
          warn "WARNING: skipped symlink '#{entry.name}' during extract_all."
          next
        end

        apply_restore_options(entry)
        if entry.directory?
          extract_all_directory(entry, destination_directory, created_dirs, &block)
        else
          entry.extract(entry.name, destination_directory:     destination_directory,
                                    create_parent_directories: true, &block)
        end
      end

      # Children are processed before their parents (longer paths first).
      created_dirs.sort_by { |_, path| -path.length }.each do |entry, path|
        apply_restore_options(entry)
        next if ::File.symlink?(path) || !::File.directory?(path)

        entry.set_extra_attributes_on_path(path)
      end

      self
    end

    # Commits changes that has been made since the previous commit to
    # the zip archive.
    #
    # Raises InvalidEntryError, and leaves the archive as it was, if an entry
    # to be kept has no valid local header, as its data cannot be found. The
    # other entries can still be saved if that entry is removed first. This is
    # also raised if the archive has been replaced since it was opened, and an
    # entry is no longer in the same place.
    def commit
      return if name.kind_of?(StringIO) || !commit_required?

      on_success_replace do |tmp_file|
        ::Zip::OutputStream.open(tmp_file, suppress_extra_fields: @suppress_extra_fields) do |zos|
          zos.with_raw_source(@name) do
            @cdir.each do |e|
              e.write_to_zip_output_stream(zos)
              e.clean_up
            end
          end
          zos.comment = comment
        end
        true
      end
      initialize_cdir(@name)
    end

    # Write buffer write changes to buffer and return
    #
    # +io+ may be the IO-like object (such as a StringIO) that this archive
    # was read from, as it is when ::open_buffer is used with a block. In that
    # case its contents are replaced with the new archive, and this Zip::File
    # is re-read from it.
    #
    # Raises InvalidEntryError if an entry has no valid local header, as #commit
    # does. If +io+ is not what this archive was read from, then part of the new
    # archive might already have been written to it.
    def write_buffer(io = ::StringIO.new)
      return io unless commit_required?
      return overwrite_source(io) if source?(io)

      write_to_buffer(io)
    end

    # Closes the zip file committing any changes that has been made.
    def close
      commit
    end

    # Returns true if any changes has been made to this archive since
    # the previous commit
    def commit_required?
      return true if @create || @cdir.dirty?

      @cdir.each do |e|
        return true if e.dirty?
      end

      false
    end

    # Searches for entry with the specified name. Returns nil if no entry
    # is found, unless Zip.allow_duplicate_entry_names is on, in which case
    # it returns an Array of every entry matching that name (empty if there
    # are none). See also get_entry
    def find_entry(entry_name)
      selected_entry = @cdir.find_entry(entry_name)
      if Zip.allow_duplicate_entry_names
        selected_entry.each { |e| apply_restore_options(e) }
      else
        return if selected_entry.nil?

        apply_restore_options(selected_entry)
      end
      selected_entry
    end

    # Searches for an entry just as find_entry, but throws Errno::ENOENT
    # if no entry is found.
    def get_entry(entry)
      selected_entry = find_entry(entry)
      not_found = Zip.allow_duplicate_entry_names ? selected_entry.empty? : selected_entry.nil?
      raise Errno::ENOENT, entry if not_found

      selected_entry
    end

    # Creates a directory
    def mkdir(entry_name, permission = 0o755)
      raise Errno::EEXIST, "File exists - #{entry_name}" if @cdir.include?(entry_name)

      entry_name = entry_name.dup.to_s
      entry_name << '/' unless entry_name.end_with?('/')
      @cdir << ::Zip::StreamableDirectory.new(@name, entry_name, nil, permission)
    end

    private

    def apply_restore_options(entry)
      entry.restore_ownership   = @restore_ownership
      entry.restore_permissions = @restore_permissions
      entry.restore_times       = @restore_times
    end

    # Extracts a directory entry for `extract_all`. A directory's permissions
    # and times are set after its contents are written, so a read-only
    # directory can still be filled. Only directories that are created here,
    # inside `destination_directory`, are recorded in `created_dirs` for that;
    # anything that already exists (including symlinks) is left alone.
    def extract_all_directory(entry, destination_directory, created_dirs, &block)
      path = entry.safe_extract_path(destination_directory)
      new_dir = !path.nil? && !::File.exist?(path) && !::File.symlink?(path)

      entry.restore_permissions = false
      entry.restore_times = false
      entry.extract(entry.name, destination_directory: destination_directory, &block)

      created_dirs << [entry, path] if new_dir && ::File.directory?(path)
    end

    # Resolves +entry+ to an Array of the Zip::Entry objects it refers to:
    # exactly [entry] if it's already a Zip::Entry, otherwise every entry
    # matching that name (one, unless Zip.allow_duplicate_entry_names is on).
    def resolve_entries(entry)
      return [entry] if entry.kind_of?(Entry)

      found = get_entry(entry)
      found.kind_of?(Array) ? found : [found]
    end

    def add_recursive_dir(entry_prefix, src_dir, depth, max_depth, continue_on_exists_proc)
      ::Dir.children(src_dir).sort.each do |child|
        src_path = ::File.join(src_dir, child)

        if ::File.symlink?(src_path)
          warn "WARNING: skipped symlink '#{src_path}' while adding directory contents."
        elsif ::File.directory?(src_path)
          entry_name = "#{entry_prefix}#{child}/"
          add(entry_name, src_path, &continue_on_exists_proc)

          if depth < max_depth
            add_recursive_dir(entry_name, src_path, depth + 1, max_depth, continue_on_exists_proc)
          else
            warn "WARNING: max_depth (#{max_depth}) reached, not descending into '#{src_path}'."
          end
        elsif ::File.file?(src_path)
          add("#{entry_prefix}#{child}", src_path, &continue_on_exists_proc)
        else
          warn "WARNING: skipped '#{src_path}' - not a regular file or directory."
        end
      end
    end

    def initialize_cdir(path_or_io, buffer: false)
      @cdir = ::Zip::CentralDirectory.new

      if ::File.size?(@name.to_s)
        # There is a file, which exists, that is associated with this zip.
        @create = false
        @file_permissions = ::File.stat(@name).mode

        if buffer
          # https://github.com/rubyzip/rubyzip/issues/119
          path_or_io.binmode if path_or_io.respond_to?(:binmode)
          @cdir.read_from_stream(path_or_io)
        else
          ::File.open(@name, 'rb') do |f|
            @cdir.read_from_stream(f)
          end
        end
      elsif buffer && path_or_io.size > 0
        # This zip is probably a non-empty StringIO.
        @create = false
        @cdir.read_from_stream(path_or_io)
      elsif buffer && !@create
        # We have a buffer, but it's empty, and we've said we're NOT creating a new zip.
        raise Error, 'Buffer has zero size. Did you mean to pass the create flag?'
      elsif !@create && ::File.empty?(@name)
        # A file exists, but it is empty, and we've said we're
        # NOT creating a new zip.
        raise Error, "File #{@name} has zero size. Did you mean to pass the create flag?"
      elsif !@create
        # If we get here, and we're not creating a new zip, then
        # everything is wrong.
        raise Error, "File #{@name} not found"
      end
    end

    # Is +io+ the String or IO-like object that this archive is read from? If
    # so, writing to it directly would overwrite entry data before it is read.
    def source?(io)
      return true if io.equal?(@name)
      return io.string.equal?(@name.string) if io.respond_to?(:string) && @name.respond_to?(:string)
      return false if @name.respond_to?(:read) || !io.respond_to?(:path)

      path = io.path
      !path.nil? && ::File.identical?(path, @name)
    end

    def write_to_buffer(io)
      ::Zip::OutputStream.write_buffer(io, suppress_extra_fields: @suppress_extra_fields) do |zos|
        zos.with_raw_source(@name) do
          @cdir.each { |e| e.write_to_zip_output_stream(zos) }
        end
        zos.comment = comment
      end
    end

    # Build the new archive separately from its source, then copy it over
    # the source, removing any of the old archive left beyond its end.
    def overwrite_source(io)
      buffer = write_to_buffer(::StringIO.new)

      io.binmode if io.respond_to?(:binmode)
      io.rewind
      io.write(buffer.string)
      io.truncate(io.pos) if io.respond_to?(:truncate)
      io.flush if io.respond_to?(:flush)

      # The entries now point at the old layout, so re-read them, as #commit does.
      initialize_cdir(io, buffer: true)
      io
    end

    def check_entry_exists(entry_name, continue_on_exists_proc, proc_name)
      return unless @cdir.include?(entry_name)

      continue_on_exists_proc ||= proc { Zip.continue_on_exists_proc }
      raise ::Zip::EntryExistsError.new proc_name, entry_name unless continue_on_exists_proc.call

      # When duplicate entry names are allowed, a truthy continue_on_exists_proc
      # means "let the new entry coexist", so the pre-existing one(s) are left
      # alone rather than being replaced.
      remove(entry_name) unless Zip.allow_duplicate_entry_names
    end

    def check_file(path)
      raise Errno::ENOENT, path unless ::File.readable?(path)
    end

    def on_success_replace
      dirname, basename = ::File.split(name)
      ::Dir::Tmpname.create(basename, dirname) do |tmp_filename|
        if yield tmp_filename
          ::File.rename(tmp_filename, name)
          ::File.chmod(@file_permissions, name) unless @create
        end
      ensure
        FileUtils.rm_f(tmp_filename)
      end
    end
  end
end

# Copyright (C) 2002, 2003 Thomas Sondergaard
# rubyzip is free software; you can redistribute it and/or
# modify it under the terms of the ruby license.
