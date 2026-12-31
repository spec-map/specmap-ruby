# frozen_string_literal: true

require "set"
require "specmap/version"

module SpecmapTracer
  ROOT = File.realpath(ENV.fetch("SPECMAP_ROOT", Dir.pwd)) + "/"
  ROOT_BYTES = ROOT.b.freeze
  MODULE_NAME = Module.instance_method(:name)
  CLASS_OF = Kernel.instance_method(:class)
  CONSTANT_NAME = /(?<![A-Za-z0-9_:])[A-Z][A-Za-z0-9_]*(?:::[A-Z][A-Za-z0-9_]*)*/
  OUT_DIR = ENV.fetch("SPECMAP_TRACE_DIR")
  IGNORED_PREFIXES = %w[vendor/ node_modules/ tmp/ log/ coverage/ .git/].freeze

  @root_files = Set.new
  @specs = Hash.new { |h, k| h[k] = Set.new }
  @indirect_dependencies = Hash.new { |h, k| h[k] = Set.new }
  @current = nil
  @booting = true
  @pending = Set.new
  @failed = Set.new
  @noted = {}.compare_by_identity
  @called = {}
  @summarizing = false
  @forked = false
  @app_booted_first = false
  @started_by_specmap = false
  @loading = false
  @booted_before_load = false
  @require_depth = 0
  @helper_start = [0, 0]
  @helper_files = {}
  @helper_paths = {}
  @fixture_files = {}
  @created = {}
  @removed = {}
  @named_constants = {}
  @reading_source = false
  @resolving = false
  @compiled = {}
  @boot_files = Set.new
  @loaded_outside_specs = Set.new
  @used_outside_specs = Set.new
  @loaded_by_specs = Set.new
  @factory_files = Hash.new { |h, k| h[k] = Set.new }
  @factory_parents = {}
  @factories_hooked = false

  class << self
    attr_reader :root_files, :specs, :indirect_dependencies, :failed

    def rel(path)
      bytes = path.to_s.b
      return nil unless bytes.start_with?(ROOT_BYTES)

      relative = bytes.byteslice(ROOT_BYTES.bytesize..).force_encoding(Encoding::UTF_8)
      return nil unless relative.valid_encoding?
      return nil if IGNORED_PREFIXES.any? { |p| relative.start_with?(p) }

      relative
    end

    def rel_any(path)
      path = path.to_s
      path = File.expand_path(path) unless path.start_with?("/")
      rel(path)
    end

    def touch(relative)
      return if relative.nil? || @summarizing

      return @root_files << relative if @booting
      return @pending << relative if @current

      @used_outside_specs << relative
      @root_files << relative
    end

    def caller_project_file(skip = 2)
      caller_locations(skip, 30)&.each do |loc|
        r = rel(loc.absolute_path)
        return r if r
      end
      nil
    end

    def read_from?(receiver, path, mode, options)
      opens_files?(receiver) && path_like?(path) && !write_only?(options.fetch(:mode, mode))
    rescue StandardError
      true
    end

    def opens_files?(receiver)
      receiver <= File ? true : false
    end

    def write_only?(mode)
      case mode
      when String then mode.start_with?("w", "a") && !mode.include?("+")
      when Integer then (mode & (File::WRONLY | File::RDWR)) == File::WRONLY
      else false
      end
    end

    def creates?(receiver, path, mode, options)
      opens_files?(receiver) && path_like?(path) && creating_mode?(options.fetch(:mode, mode))
    rescue StandardError
      false
    end

    def creating_mode?(mode)
      case mode
      when String then mode.start_with?("w", "a")
      when Integer then (mode & File::CREAT) == File::CREAT
      else false
      end
    end

    def note_write(path)
      return unless path_like?(path)

      path = path.to_path if path.respond_to?(:to_path)
      target = rel_any(path)
      return if target.nil? || @created.key?(target) || @removed.key?(target)

      @created[target] = true unless on_disk?(path)
    rescue StandardError
      nil
    end

    def note_removed(path)
      return unless path_like?(path)

      target = rel_any(path.respond_to?(:to_path) ? path.to_path : path)
      @removed[target] = true if target && !@created.key?(target)
    rescue StandardError
      nil
    end

    def note_renamed(from, to)
      source = rel_any(from.respond_to?(:to_path) ? from.to_path : from)
      note_write(to) if source.nil? || @created.key?(source)
      note_removed(from)
    rescue StandardError
      nil
    end

    def on_disk?(path)
      File.lstat(path)
      true
    rescue SystemCallError
      false
    end

    def path_like?(path)
      path.is_a?(String) || path.respond_to?(:to_path)
    end

    def note_opened(receiver, args, options)
      note_write(args.first) if creates?(receiver, args.first, args[1], options)
      note_open(args.first) if read_from?(receiver, args.first, args[1], options)
    end

    def note_open(path)
      return if @reading_source

      target = rel_any(path.respond_to?(:to_path) ? path.to_path : path)
      return unless target

      source = caller_project_file(3)
      @indirect_dependencies[source] << target if source && source != target
      touch(target)
    rescue StandardError
      nil
    end

    def note_probe(path)
      return unless path_like?(path)

      target = rel_any(path.respond_to?(:to_path) ? path.to_path : path)
      return unless target

      source = probing_project_file
      return unless source

      @indirect_dependencies[source] << target if source != target
      touch(target)
    rescue StandardError
      nil
    end

    def probing_project_file
      frame = caller_locations(3, 3)&.find { |location| location.absolute_path }
      frame && rel(frame.absolute_path)
    end

    def note_class(klass)
      return if @resolving

      return if @noted.key?(klass)

      @noted[klass] = true
      return if example_group?(klass)

      names = klass.ancestors.filter_map { |mod| MODULE_NAME.bind_call(mod) }
      names.dup.each do |name|
        parts = name.split("::")
        (1...parts.size).each { |i| names << parts[0, i].join("::") }
      end
      names.uniq.each do |name|
        loc = source_file_of(name)
        touch(rel(loc)) if loc
      end
    rescue StandardError
      nil
    end

    def hook_value_object(made)
      made.singleton_class.prepend(ValueObjectHooks) if Class === made
      made
    rescue StandardError
      made
    end

    def note_stubbed(object)
      note_class(Module === object ? object : CLASS_OF.bind_call(object))
    rescue StandardError
      nil
    end

    def credit_named_constants
      constants_named_in(@current).each { |name| credit_constant(name) }
    rescue StandardError
      nil
    end

    def constants_named_in(spec_file)
      @named_constants[spec_file] ||= source_of(spec_file).scan(CONSTANT_NAME).uniq
    end

    def source_of(spec_file)
      @reading_source = true
      File.binread(File.join(ROOT, spec_file))
    rescue SystemCallError
      ""
    ensure
      @reading_source = false
    end

    def credit_constant(name)
      scope = Object
      name.split("::").each do |part|
        return unless Module === scope && scope.const_defined?(part) && !scope.autoload?(part)

        file = rel(scope.const_source_location(part)&.first)
        scope = resolve_quietly(scope, part)
        next if file.nil? || @root_files.include?(file)

        touch(file)
        note_class(scope) if Module === scope
      end
    rescue StandardError, LoadError
      nil
    end

    def resolve_quietly(scope, part)
      @resolving = true
      scope.const_get(part)
    ensure
      @resolving = false
    end

    def source_file_of(constant_name)
      Object.const_source_location(constant_name)&.first
    rescue NameError
      nil
    end

    def note_call(callee)
      @called[callee] = true
      return if @booting || @summarizing

      frame = caller_locations(2, 1)&.first
      return unless frame && class_level?(frame.label.to_s)

      source = rel(frame.absolute_path)
      @indirect_dependencies[source] << callee if source && source != callee
    rescue StandardError
      nil
    end

    def class_level?(label)
      label.include?(".") && !label.include?("#")
    end

    def example_group?(klass)
      defined?(RSpec::Core::ExampleGroup) && klass < RSpec::Core::ExampleGroup
    end

    def note_required(first_new_feature)
      return if @booting

      source = caller_project_file(3)
      return unless source

      $LOADED_FEATURES[first_new_feature..].each do |feature|
        target = rel(feature)
        @indirect_dependencies[source] << target if target && target != source
      end
    rescue StandardError
      nil
    end

    def note_required_again(name)
      return if @booting || !name.is_a?(String)

      source = rel(caller_locations(2, 1)&.first&.absolute_path)
      return unless source

      target = helper_file(name)
      @indirect_dependencies[source] << target if target && target != source
    rescue StandardError
      nil
    end

    def hook_factories
      return if @factories_hooked
      return unless defined?(::FactoryBot::Syntax::Default::DSL) && defined?(::FactoryBot::Factory)

      @factories_hooked = true
      ::FactoryBot::Syntax::Default::DSL.prepend(FactoryDefinitionHooks)
      ::FactoryBot::Factory.prepend(FactoryUseHooks)
    rescue StandardError
      nil
    end

    def note_factory_defined(name, options, block)
      file = rel(block&.source_location&.first) || caller_project_file(3)
      return unless file

      @factory_files[name.to_s] << file
      parent = options[:parent] if options.is_a?(Hash)
      @factory_parents[name.to_s] = parent.to_s if parent
    rescue StandardError
      nil
    end

    def note_factory_used(name)
      visited = {}
      current = name.to_s
      while current && !visited[current]
        visited[current] = true
        @factory_files[current].each { |file| touch(file) } if @factory_files.key?(current)
        current = @factory_parents[current]
      end
    rescue StandardError
      nil
    end

    def note_fixtures(test_class)
      directories = Array(test_class.fixture_paths).map(&:to_s)
      names = Array(test_class.fixture_table_names).map(&:to_s)
      fixture_files(directories, names).each { |file| touch(file) }
    rescue StandardError
      nil
    end

    def fixture_files(directories, names)
      @fixture_files[[directories, names]] ||= directories.product(names).flat_map do |directory, name|
        Dir.glob("#{directory}/#{name}{.yml,/{**,*}/*.yml}").filter_map { |file| rel_any(file) }
      end
    end

    def started_by_specmap!
      @started_by_specmap = true
    end

    def rspec_stopped_early?
      return false unless defined?(::RSpec) && ::RSpec.respond_to?(:world)

      world = ::RSpec.world
      stopped = world.respond_to?(:wants_to_quit) && world.wants_to_quit
      quitting = world.respond_to?(:rspec_is_quitting) && world.rspec_is_quitting
      stopped || quitting ? true : false
    rescue StandardError
      false
    end

    def rspec_inclusion_filter
      return nil unless defined?(::RSpec) && ::RSpec.respond_to?(:world)

      inclusions = ::RSpec.world.filter_manager.inclusions
      inclusions.empty? ? nil : inclusions.description
    rescue StandardError
      nil
    end

    def rspec_status_file
      return nil unless defined?(::RSpec) && ::RSpec.respond_to?(:configuration)

      path = ::RSpec.configuration.example_status_persistence_file_path
      path && rel_any(path)
    rescue StandardError
      nil
    end

    def rspec_dry_run?
      return false unless defined?(::RSpec) && ::RSpec.respond_to?(:configuration)

      ::RSpec.configuration.dry_run? ? true : false
    rescue StandardError
      false
    end

    def rails_booted?
      return false unless defined?(::Rails) && ::Rails.instance_variable_defined?(:@application)

      app = ::Rails.instance_variable_get(:@application)
      app.respond_to?(:initialized?) && app.initialized? ? true : false
    rescue StandardError
      false
    end

    def start_watching
      @app_booted_first = rails_booted?
      @seen = {}
      @native_loaded = load_native
      SpecmapNative.start(ROOT, IGNORED_PREFIXES, self, @seen, @compiled, @called) if @native_loaded
    end

    def load_native
      require "specmap_native"
      true
    rescue LoadError
      false
    end

    def native_loaded?
      @native_loaded == true
    end

    def watch(iseq)
      SpecmapNative.watch(iseq) if @native_loaded
      nil
    rescue StandardError
      nil
    end

    def disable_bootsnap_compile_cache
      ENV["DISABLE_BOOTSNAP_COMPILE_CACHE"] = "1"
    end

    def forget_noted_and_called
      @noted.clear
      @called.clear
      return unless @native_loaded

      SpecmapNative.reset_noted
      SpecmapNative.reset_called
    end

    def drain_seen
      files = @seen.keys
      @seen.clear
      SpecmapNative.reset_seen if @native_loaded
      @compiled.clear
      files
    end

    def drain_seen_outside_specs
      @seen.each { |file, how| (how == :loaded ? @loaded_outside_specs : @used_outside_specs) << file }
      drain_seen
    end

    def only_loaded_outside_specs
      (@loaded_outside_specs - @used_outside_specs - @boot_files).to_a & @root_files.to_a
    end

    def preloaded_project_files
      $LOADED_FEATURES.filter_map { |feature| rel(feature) }
    end

    def end_boot!
      forget_noted_and_called
      drain_seen.each { |f| @root_files << f }
      @root_files.merge(preloaded_project_files)
      @root_files.merge(@pending)
      @pending.clear
      @boot_files = @root_files.dup
      @booting = false
    end

    def draw_lazy_routes
      run_outside_any_spec_is_root
      app = defined?(::Rails) && ::Rails.respond_to?(:application) && ::Rails.application
      app.reload_routes_unless_loaded if app.respond_to?(:reload_routes_unless_loaded)
    rescue StandardError
      nil
    ensure
      drain_seen.each do |file|
        @used_outside_specs << file
        @root_files << file
      end
    end

    def begin_load(file)
      forget_noted_and_called
      drain_seen
      @pending.clear
      @current = rel_any(file) || file.to_s.sub(%r{\A\./}, "")
      @require_depth = 0
      @booted_before_load = rails_booted?
      @loading = true
    end

    def app_booted_while_loading?
      @loading && !@booted_before_load && rails_booted?
    end

    def boot_while_loading_is_root
      (drain_seen + @pending.to_a + preloaded_project_files).each do |file|
        @root_files << file unless file == @current
      end
      @pending.clear
      @booted_before_load = true
    end

    def enter_require
      return unless @loading

      @require_depth += 1
      @helper_start = [@seen.size, @pending.size] if @require_depth == 1
    rescue StandardError
      nil
    end

    def leave_require(name, loaded)
      return unless @loading

      @require_depth -= 1
      return if @require_depth.positive?

      if app_booted_while_loading?
        boot_while_loading_is_root if required_by_spec_file?
      else
        credit_helper(name, loaded)
      end
    rescue StandardError
      nil
    end

    def required_by_spec_file?
      rel(caller_locations(3, 1)&.first&.absolute_path) == @current
    end

    def credit_helper(name, loaded)
      return if loaded.nil? || !name.is_a?(String)

      helper = helper_file(name)
      return unless helper

      if loaded
        @helper_files[helper] = (@seen.keys[@helper_start[0]..] || []) + (@pending.to_a[@helper_start[1]..] || [])
      else
        @pending << helper
        @pending.merge(@helper_files[helper] || [])
      end
    end

    def helper_file(name)
      @helper_paths[name] = rel($LOAD_PATH.resolve_feature_path(name)&.last) || false unless @helper_paths.key?(name)
      @helper_paths[name] || nil
    end

    def end_load
      boot_while_loading_is_root if app_booted_while_loading?
      @loading = false
      @loaded_by_specs.merge(@compiled.keys)
      @specs[@current].merge(drain_seen)
      @specs[@current].merge(@pending)
      @pending.clear
      @current = nil
    end

    def begin_group(spec_file)
      forget_noted_and_called
      run_outside_any_spec_is_root
      @pending.clear
      @current = spec_file
    end

    def run_outside_any_spec_is_root
      drain_seen_outside_specs.each { |file| @root_files << file unless @specs.key?(file) }
    end

    def end_group
      credit_named_constants
      files = drain_seen
      @specs[@current].merge(files)
      @specs[@current].merge(@pending)
      @pending.clear
      @current = nil
    end

    def begin_summary
      drain_seen_outside_specs.each { |f| @root_files << f } unless @current
      @summarizing = true
    end

    def end_summary
      @summarizing = false
    end

    def credit_loaded_files
      return unless @current && Ractor.current == Ractor.main

      @pending.merge(preloaded_project_files)
    end

    def forked!
      @forked = true
    end

    def credit_child_work
      return unless @forked && @current

      @specs[@current].merge(drain_seen)
      @specs[@current].merge(@pending)
      @pending.clear
    end

    def write_before_process_ends
      write!
    rescue StandardError
      nil
    end

    def write!
      credit_child_work
      end_boot! if @booting
      require "fileutils"
      require "json"
      FileUtils.mkdir_p(OUT_DIR)
      bookkeeping = [rspec_status_file].compact
      payload = {
        "root" => (@root_files.to_a - bookkeeping).sort,
        "specs" => @specs.transform_values { |v| (v.to_a - bookkeeping).sort },
        "indirect_dependencies" => @indirect_dependencies.transform_values { |v| (v.to_a - bookkeeping).sort },
        "failed" => @failed.to_a.sort,
        "created" => @created.keys.sort,
        "loaded_outside_specs" => only_loaded_outside_specs.sort,
        "loaded_by_specs" => @loaded_by_specs.to_a.sort,
        "ruby_version" => RUBY_VERSION,
        "app_booted_before_tracer" => @started_by_specmap && @app_booted_first,
        "rspec_stopped_early" => @started_by_specmap && rspec_stopped_early?,
        "rspec_inclusion_filter" => @started_by_specmap ? rspec_inclusion_filter : nil,
        "rspec_dry_run" => @started_by_specmap && rspec_dry_run?,
        "native_tracer_missing" => !native_loaded?,
        "payload_version" => Specmap::PAYLOAD_VERSION
      }
      File.write(File.join(OUT_DIR, "trace-#{Process.pid}.json"), JSON.pretty_generate(payload))
    end
  end

  module FileHooks
    def read(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
    def readlines(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
    def foreach(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
    def binread(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
    def open(*args, **kw, &blk) = (SpecmapTracer.note_opened(self, args, kw); super)
    def new(*args, **kw, &blk) = (SpecmapTracer.note_opened(self, args, kw); super)

    def copy_stream(source, *args, **kw)
      SpecmapTracer.note_open(source) if SpecmapTracer.path_like?(source)
      SpecmapTracer.note_write(args.first)
      super
    end
  end

  module WriteHooks
    def write(path, *args, **kw) = (SpecmapTracer.note_write(path); super)
    def binwrite(path, *args, **kw) = (SpecmapTracer.note_write(path); super)
  end

  module RemoveHooks
    def delete(*paths) = (paths.each { |path| SpecmapTracer.note_removed(path) }; super)
    def unlink(*paths) = (paths.each { |path| SpecmapTracer.note_removed(path) }; super)
    def rename(from, to) = (SpecmapTracer.note_renamed(from, to); super)
  end

  module ExistenceHooks
    def exist?(path) = (SpecmapTracer.note_probe(path); super)
    def file?(path) = (SpecmapTracer.note_probe(path); super)
    def directory?(path) = (SpecmapTracer.note_probe(path); super)
    def readable?(path) = (SpecmapTracer.note_probe(path); super)
    def size?(path) = (SpecmapTracer.note_probe(path); super)
    def zero?(path) = (SpecmapTracer.note_probe(path); super)
    def empty?(path) = (SpecmapTracer.note_probe(path); super)
  end

  module KernelOpenHook
    private def open(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
  end

  module KernelDotOpenHook
    def open(path, *args, **kw, &blk) = (SpecmapTracer.note_open(path) if SpecmapTracer.path_like?(path); super)
  end

  module ConstHooks
    def const_get(*args)
      found = super
      SpecmapTracer.note_class(found) if found.is_a?(Module)
      found
    end
  end

  module RequireHooks
    private

    def require(name)
      first_new_feature = $LOADED_FEATURES.size
      SpecmapTracer.enter_require
      loaded = super
      if $LOADED_FEATURES.size > first_new_feature
        SpecmapTracer.hook_factories
        SpecmapTracer.note_required(first_new_feature)
      elsif loaded == false
        SpecmapTracer.note_required_again(name)
      end
      loaded
    ensure
      SpecmapTracer.leave_require(name, loaded)
    end
  end

  module ForkHook
    def _fork
      pid = super
      SpecmapTracer.forked! if pid.zero?
      pid
    end
  end

  module RactorHook
    def new(*args, **kw, &blk)
      begin
        SpecmapTracer.credit_loaded_files
      rescue StandardError
        nil
      end
      super
    end
  end

  module ProcessEndHooks
    def exit!(*args)
      SpecmapTracer.write_before_process_ends
      super
    end

    def exec(*args, **kw)
      SpecmapTracer.write_before_process_ends
      super
    end
  end

  module IseqEvalHook
    def eval
      SpecmapTracer.watch(self)
      super
    end
  end

  module ClassHooks
    def new(*args, **kw, &blk)
      SpecmapTracer.note_class(self)
      super
    end

    def allocate
      SpecmapTracer.note_class(self)
      super
    end
  end

  module ValueObjectHooks
    def new(*args, **kw, &blk)
      SpecmapTracer.note_class(self)
      super
    end

    def [](*args, **kw, &blk)
      SpecmapTracer.note_class(self)
      super
    end
  end

  module FactoryDefinitionHooks
    def factory(name, options = {}, &block)
      SpecmapTracer.note_factory_defined(name, options, block)
      super
    end
  end

  module FactoryUseHooks
    def run(*args, &block)
      SpecmapTracer.note_factory_used(name)
      super
    end
  end

  module DataDefineHook
    def define(*args, &blk)
      SpecmapTracer.hook_value_object(super)
    end
  end

  module StructNewHook
    def new(*args, **kw, &blk)
      SpecmapTracer.hook_value_object(super)
    end
  end
end

File.singleton_class.prepend(SpecmapTracer::FileHooks)
IO.singleton_class.prepend(SpecmapTracer::FileHooks)
File.singleton_class.prepend(SpecmapTracer::WriteHooks)
IO.singleton_class.prepend(SpecmapTracer::WriteHooks)
File.singleton_class.prepend(SpecmapTracer::RemoveHooks)
File.singleton_class.prepend(SpecmapTracer::ExistenceHooks)
FileTest.singleton_class.prepend(SpecmapTracer::ExistenceHooks)
Dir.singleton_class.prepend(SpecmapTracer::ExistenceHooks)
Object.prepend(SpecmapTracer::RequireHooks)
Object.prepend(SpecmapTracer::KernelOpenHook)
Kernel.singleton_class.prepend(SpecmapTracer::KernelDotOpenHook)
RubyVM::InstructionSequence.prepend(SpecmapTracer::IseqEvalHook)
Class.prepend(SpecmapTracer::ClassHooks)
Data.singleton_class.prepend(SpecmapTracer::DataDefineHook)
Struct.singleton_class.prepend(SpecmapTracer::StructNewHook)
Module.prepend(SpecmapTracer::ConstHooks)
Process.singleton_class.prepend(SpecmapTracer::ForkHook)
Ractor.singleton_class.prepend(SpecmapTracer::RactorHook)
Process.singleton_class.prepend(SpecmapTracer::ProcessEndHooks)
Object.prepend(SpecmapTracer::ProcessEndHooks)

SpecmapTracer.disable_bootsnap_compile_cache
SpecmapTracer.start_watching
at_exit { SpecmapTracer.write! }
