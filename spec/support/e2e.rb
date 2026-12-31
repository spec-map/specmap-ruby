# frozen_string_literal: true

require "bundler"
require "fileutils"
require "json"
require "open3"
require "tmpdir"

module E2E
  ROOT = File.expand_path("../..", __dir__)
  EXAMPLE_REPOSITORY = "spec-map/specmap"
  EXAMPLE_REF = "b69d9490376cfd941a3764bfa2a16b344de23c14"
  CACHE = File.join(ROOT, "tmp", "e2e")
  SHAPE_SPECS = %w[
    spec/lib/block_runner_first_spec.rb
    spec/lib/block_runner_second_spec.rb
    spec/lib/quote_desk_first_spec.rb
    spec/lib/quote_desk_second_spec.rb
    spec/lib/threaded_report_first_spec.rb
    spec/lib/threaded_report_second_spec.rb
    spec/models/integrations/airtable_spec.rb
    spec/models/integrations/hubspot_spec.rb
    spec/lib/retry_union_spec.rb
    spec/lib/boot_versus_spec_loaded_spec.rb
  ].freeze

  module_function

  def run(env, *command, chdir:)
    output, status = Bundler.with_unbundled_env { Open3.capture2e(env, *command, chdir: chdir) }
    raise "command failed (#{status.exitstatus}): #{command.join(" ")}\n#{output}" unless status.success?

    output
  end

  def example_checkout
    @example_checkout ||= begin
      checkout = File.join(CACHE, "specmap-#{EXAMPLE_REF[0, 12]}")
      unless Dir.exist?(checkout)
        FileUtils.mkdir_p(CACHE)
        run({}, "gh", "repo", "clone", EXAMPLE_REPOSITORY, checkout, chdir: ROOT)
        run({}, "git", "checkout", "--quiet", EXAMPLE_REF, chdir: checkout)
      end
      checkout
    end
  end

  def example_app
    File.join(example_checkout, "examples", "rails_app")
  end

  def build_gem
    @build_gem ||= begin
      run({}, "gem", "build", "--quiet", "specmap.gemspec", chdir: ROOT)
      Dir[File.join(ROOT, "specmap-*.gem")].max_by { |file| File.mtime(file) }
    end
  end

  def install_gem(home, env = {})
    FileUtils.mkdir_p(home)
    run({ "GEM_HOME" => home }.merge(env), "gem", "install", "--local", "--no-document", build_gem, chdir: ROOT)
  end

  def probe(home)
    environment = { "GEM_HOME" => home, "GEM_PATH" => home }
    JSON.parse(run(environment, "ruby", "-rspecmap/probe", "-e", "Specmap::Probe.print", chdir: ROOT))
  end

  def failing_compiler_path
    @failing_compiler_path ||= begin
      directory = Dir.mktmpdir("specmap-no-compiler")
      compiler = RbConfig::CONFIG["CC"].split.first
      File.write(File.join(directory, compiler), "#!/bin/sh\nexit 1\n")
      File.chmod(0o755, File.join(directory, compiler))
      "#{directory}:#{ENV.fetch("PATH")}"
    end
  end

  def version
    File.read(File.join(ROOT, "lib", "specmap", "version.rb"))[/VERSION = "([^"]+)"/, 1]
  end

  def traced_example_run
    @traced_example_run ||= begin
      work = Dir.mktmpdir("specmap-example")
      home = Dir.mktmpdir("specmap-gems")
      FileUtils.cp_r(File.join(example_app, "."), work)
      install_gem(home)
      gemfile = File.join(work, "Gemfile")
      File.write(gemfile, File.read(gemfile) + "\ngem \"specmap\", \"= #{version}\", group: :test\n")
      environment = { "GEM_HOME" => home, "GEM_PATH" => [home, Gem.default_dir].join(":") }
      run(environment, "bundle", "install", "--local", chdir: work)
      traces = File.join(work, "traces")
      environment = environment.merge(
        "RAILS_ENV" => "test",
        "RUBYOPT" => "-rspecmap/tracer_entry",
        "SPECMAP_ROOT" => work,
        "SPECMAP_TRACE_DIR" => traces
      )
      run(environment, "bundle", "exec", "rspec", "--require", "specmap/tracer_rspec", *SHAPE_SPECS, chdir: work)
      JSON.parse(File.read(Dir[File.join(traces, "trace-*.json")].fetch(0)))
    end
  end
end
