class PrivateExportDiskInventory
  class UnsafePath < StandardError; end

  KEY_PATTERN = /\A[a-z0-9]{28,100}\z/
  DIRECTORY_PATTERN = /\A[a-z0-9]{2}\z/

  def initialize(root:)
    @root = File.expand_path(root)
  end

  def validate!
    original = File.lstat(@root)
    Pathname.new(@root).ascend do |path|
      raise UnsafePath, "Diagnostic root must have no symlink components" if File.lstat(path).symlink?
    end
    raise UnsafePath, "Diagnostic root must be a directory" unless File.directory?(@root)

    current = File.lstat(@root)
    @root_identity = [ original.dev, original.ino ]
    raise UnsafePath, "Diagnostic root changed" unless @root_identity == [ current.dev, current.ino ] &&
      File.realpath(@root) == @root
  end

  def stat(key)
    raise UnsafePath, "Invalid diagnostic object key" unless key.match?(KEY_PATTERN)

    directory(@root) do |root|
      directory("#{root}/#{key[0, 2]}") do |first|
        directory("#{first}/#{key[2, 2]}") do |second|
          entry = File.lstat("#{second}/#{key}")
          raise UnsafePath, "Diagnostic object must be a regular file" unless entry.file?

          { size: entry.size, modified_at: entry.mtime, signature: [ entry.dev, entry.ino, entry.size, entry.mtime, entry.ctime ] }
        end
      end
    end
  rescue Errno::ENOENT
    nil
  end

  def each_entry(check:)
    return enum_for(:each_entry, check: check) unless block_given?

    directory(@root) do |root|
      walk(root, parts: [], check: check) { |entry| yield entry }
    end
  end

  private
    # Directory descriptors pin each parent; a renamed/replaced symlink cannot redirect traversal.
    def directory(path)
      File.open(path, File::RDONLY | File::NOFOLLOW) do |handle|
        raise UnsafePath, "Diagnostic parent must be a directory" unless handle.stat.directory?
        if path == @root && @root_identity != [ handle.stat.dev, handle.stat.ino ]
          raise UnsafePath, "Diagnostic root changed"
        end

        yield "/proc/self/fd/#{handle.fileno}"
      end
    rescue Errno::ELOOP, Errno::ENOTDIR
      raise UnsafePath, "Symlink or invalid diagnostic directory"
    end

    def walk(parent, parts:, check:, &block)
      Dir.each_child(parent) do |name|
        check.call
        path = "#{parent}/#{name}"
        entry = File.lstat(path)
        if parts.size < 2 && entry.directory? && name.match?(DIRECTORY_PATTERN)
          directory(path) { walk(it, parts: parts + [ name ], check: check, &block) }
        elsif parts.size == 2 && entry.file? && name.match?(KEY_PATTERN) && name.start_with?(parts.join)
          yield({ key: name })
        else
          yield({ error: "unsafe_entry" })
        end
      rescue Errno::ENOENT
        yield({ error: "entry_changed" })
      rescue Errno::EACCES, Errno::EPERM
        yield({ error: "access_denied" })
      rescue UnsafePath
        yield({ error: "unsafe_entry" })
      end
    end
end
