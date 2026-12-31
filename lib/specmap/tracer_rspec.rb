# frozen_string_literal: true

require "specmap/tracer"

SpecmapTracer.started_by_specmap!

module SpecmapTracer
  module LoadHooks
    def load_spec_files
      SpecmapTracer.end_boot!
      super
    end

    def load_file_handling_errors(method, file)
      SpecmapTracer.begin_load(file)
      super
    ensure
      SpecmapTracer.end_load
    end
  end
end
RSpec::Core::Configuration.prepend(SpecmapTracer::LoadHooks)

class SpecmapTracerGroupListener
  def example_group_started(notification)
    return unless top_level?(notification.group)

    @errors_before_group = errors_outside_examples
    SpecmapTracer.begin_group(spec_file(notification.group))
  end

  def example_group_finished(notification)
    return unless top_level?(notification.group)

    SpecmapTracer.failed << spec_file(notification.group) if errors_outside_examples > @errors_before_group.to_i
    SpecmapTracer.end_group
  end

  private

  def errors_outside_examples
    RSpec.configuration.reporter.instance_variable_get(:@non_example_exception_count).to_i
  rescue StandardError
    0
  end

  def top_level?(group)
    group.parent_groups.size == 1
  end

  def spec_file(group)
    path = group.metadata[:rerun_file_path].to_s.sub(%r{\A\./}, "")
    SpecmapTracer.rel_any(path) || path
  end
end

class SpecmapTracerSummaryListener
  def start_dump(_notification)
    SpecmapTracer.begin_summary
  end

  def close(_notification)
    SpecmapTracer.end_summary
  end
end

RSpec.configure do |config|
  config.before(:suite) do
    SpecmapTracer.draw_lazy_routes
    RSpec.configuration.reporter.register_listener(
      SpecmapTracerGroupListener.new, :example_group_started, :example_group_finished
    )
    RSpec.configuration.reporter.register_listener(SpecmapTracerSummaryListener.new, :start_dump, :close)
  end
end

class SpecmapTracerFailureListener
  def example_failed(notification)
    file = notification.example.metadata[:rerun_file_path].to_s.sub(%r{\A\./}, "")
    SpecmapTracer.failed << file
  end
end

RSpec.configure do |config|
  config.before(:suite) { RSpec.configuration.reporter.register_listener(SpecmapTracerFailureListener.new, :example_failed) }
end

module SpecmapTracer
  module SidekiqEnqueueHooks
    %i[perform_async perform_in perform_at perform_bulk set].each do |enqueue|
      define_method(enqueue) do |*args, **options, &block|
        SpecmapTracer.note_class(self)
        super(*args, **options, &block)
      end
    end
  end

  module MockSpaceHooks
    def proxy_for(object)
      SpecmapTracer.note_stubbed(object)
      super
    end
  end
end

RSpec.configure do |config|
  config.before(:suite) do
    RSpec::Mocks::Space.prepend(SpecmapTracer::MockSpaceHooks) if defined?(RSpec::Mocks::Space)
    Sidekiq::Job::ClassMethods.prepend(SpecmapTracer::SidekiqEnqueueHooks) if defined?(Sidekiq::Job::ClassMethods)
  end
end

RSpec.configure do |config|
  config.before(:suite) do
    next unless defined?(ActiveSupport::Notifications)

    %w[render_template.action_view render_layout.action_view render_partial.action_view].each do |event|
      ActiveSupport::Notifications.subscribe(event) do |*, payload|
        id = payload[:identifier]
        SpecmapTracer.touch(SpecmapTracer.rel(id)) if id
      end
    end

    if defined?(ActiveRecord::TestFixtures)
      ActiveRecord::TestFixtures.prepend(Module.new do
        def setup_fixtures(*args, **kw, &blk)
          SpecmapTracer.note_fixtures(self.class)
          super
        end
      end)
    end

    if defined?(I18n)
      I18n.singleton_class.prepend(Module.new do
        def translate(*args, **kw)
          source = SpecmapTracer.caller_project_file(2)
          if source
            I18n.load_path.each do |p|
              t = SpecmapTracer.rel_any(p)
              SpecmapTracer.indirect_dependencies[source] << t if t
              SpecmapTracer.touch(t)
            end
          end
          super
        end
        alias_method :t, :translate
      end)
    end
  end
end
