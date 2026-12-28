# frozen_string_literal: true

require 'monitor'
require 'set'
require 'iuid/version'

class Iuid
  MONITORS_MUTEX = Mutex.new
  @monitors = {}

  class << self
    def monitor_for(path)
      MONITORS_MUTEX.synchronize do
        @monitors[path] ||= Monitor.new
      end
    end

    def default_config_template
      @default_config_template ||= begin
        require 'yaml'
        file = File.expand_path(File.join(File.dirname(__FILE__), 'iuid', 'default_config.yaml'))
        content = File.read(file)
        YAML.respond_to?(:unsafe_load) ? YAML.unsafe_load(content) : YAML.load(content)
      end
    end
  end

  def initialize(config_file = nil)
    if config_file
      @config_file = File.expand_path(config_file)
    elsif File.exist?(def_config_file = File.expand_path('~/.iuid.yaml')) || File.exist?(def_config_file = File.expand_path('/etc/iuid.yaml'))
      @config_file = def_config_file
    end
  end

  def create(name, category)
    uid = get(name)
    return uid unless uid.nil?

    write_transaction do
      uid = cache.fetch(name)
      return uid unless uid.nil?

      uids = alluids
      uid = allocate_next_uid(category, uids)
      set_with_uids(name, uid, uids)
    end
  end

  def get(name)
    read_transaction { cache.fetch(name) }
  end

  def delete(name)
    write_transaction { cache.delete(name) }
  end

  def set(name, uid)
    write_transaction { set_with_uids(name, uid, alluids) }
  end

  protected

  def next_uid(category)
    write_transaction { allocate_next_uid(category, alluids) }
  end

  private

  def set_with_uids(name, uid, uids)
    uid = uid.to_i if uid.is_a?(String) && uid =~ /\A\d+\z/
    cache[name] = uid
    cache['_all_uids'] = (uids | [uid])
    uid
  end

  def allocate_next_uid(category, uids)
    raise "Category #{category} is not configured!" unless (max_uid = categories[category])

    if (curr_uid = cache["_category_#{category}_curr_uid"]) || (max_uid && uids.include?(curr_uid = max_uid))
      uid = curr_uid + 1
      if uids.include?(uid)
        uids_set = uids.to_set
        uid += 1 while uids_set.include?(uid)
      end
      raise "Max uid is 4294967295" if uid > 4294967295
      if (coll_category = categories.keys.find { |c| categories[c] > max_uid && uid >= categories[c] })
        raise "Next available uid #{uid} collides with category #{coll_category}"
      end
    else
      uid = max_uid
    end
    cache["_category_#{category}_curr_uid"] = uid
    uid
  end

  def cache
    @cache ||= build_cache
  end

  def monitor
    cache
    @monitor
  end

  def read_transaction(&block)
    monitor.synchronize(&block)
  end

  def write_transaction(&block)
    monitor.synchronize do
      if @pstore_adapter
        @pstore_adapter.send(:transaction, false, &block)
      elsif @lock_file_path
        with_file_lock(&block)
      else
        yield
      end
    end
  end

  def with_file_lock
    lock_key = :"iuid_flock_#{@lock_file_path}"
    return yield if Thread.current[lock_key]

    File.open(@lock_file_path, File::RDWR | File::CREAT, 0o600) do |f|
      f.flock(File::LOCK_EX)
      Thread.current[lock_key] = true
      yield
    ensure
      Thread.current[lock_key] = nil
    end
  end

  def alluids
    cache.fetch('_all_uids', [])
  end

  def categories
    config['categories'] || {}
  end

  def build_cache
    require 'moneta'
    lconfig = config
    opts = lconfig['adapter_options'] || {}
    store = Moneta.new(lconfig['adapter'], opts)

    curr = store
    curr = curr.adapter while curr.respond_to?(:adapter)
    @pstore_adapter = curr if defined?(::Moneta::Adapters::PStore) && curr.is_a?(::Moneta::Adapters::PStore)

    file_path = opts[:file] || opts['file'] || opts[:dir] || opts['dir']
    if file_path
      expanded = File.expand_path(file_path)
      @monitor = self.class.monitor_for(expanded)
      @lock_file_path = "#{expanded}.lock" unless @pstore_adapter
    else
      @monitor = Monitor.new
      @lock_file_path = nil
    end

    store
  end

  def config
    @config ||= read_config
  end

  def read_config
    if @config_file.nil?
      default_config
    else
      raise "Configfile #{@config_file} does not exist!" unless File.exist?(@config_file)

      content = File.read(@config_file)
      config_data = YAML.respond_to?(:unsafe_load) ? YAML.unsafe_load(content) : YAML.load(content)
      default_config.merge(config_data)
    end
  end

  def default_config
    Marshal.load(Marshal.dump(self.class.default_config_template))
  end
end
