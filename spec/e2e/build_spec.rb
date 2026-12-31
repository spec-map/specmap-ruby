# frozen_string_literal: true

require "e2e"

RSpec.describe "building and installing the gem" do
  let(:home) { Dir.mktmpdir("specmap-gem-home") }

  after { FileUtils.remove_entry(home) }

  it "installs from the local gem file" do
    E2E.install_gem(home)
    expect(E2E.probe(home)["gem_version"]).to eq(E2E.version)
  end

  it "builds the native extension when a compiler is present" do
    E2E.install_gem(home)
    expect(E2E.probe(home)["native"]).to be(true)
  end

  it "reports the payload version the Rust side checks" do
    E2E.install_gem(home)
    expect(E2E.probe(home)["payload_version"]).to eq(1)
  end

  it "reports where the tracer loads from, so RUBYLIB can reach it in every Ruby process" do
    E2E.install_gem(home)
    expect(E2E.probe(home)["load_paths"]).to include(a_string_ending_with("/lib"))
  end

  it "reports the native extension folder among the load paths" do
    E2E.install_gem(home)
    expect(E2E.probe(home)["load_paths"].map { |path| File.exist?(File.join(path, "specmap_native.#{RbConfig::CONFIG["DLEXT"]}")) }).to include(true)
  end

  it "keeps the minimum Ruby of the tracer entry equal to the one the gemspec requires" do
    entry = File.read(File.join(E2E::ROOT, "lib", "specmap", "tracer_entry.rb"))[/MINIMUM_RUBY = \[(\d+), (\d+), (\d+)\]/]
    required = Gem::Specification.load(File.join(E2E::ROOT, "specmap.gemspec")).required_ruby_version.to_s[/\d+\.\d+\.\d+/]
    expect(entry.scan(/\d+/).join(".")).to eq(required)
  end

  it "still installs when no compiler works" do
    expect { E2E.install_gem(home, "PATH" => E2E.failing_compiler_path) }.not_to raise_error
  end

  it "reports the tracer as unavailable when no compiler worked" do
    E2E.install_gem(home, "PATH" => E2E.failing_compiler_path)
    expect(E2E.probe(home)["native"]).to be(false)
  end

  it "says why the native extension could not load" do
    E2E.install_gem(home, "PATH" => E2E.failing_compiler_path)
    expect(E2E.probe(home)["native_error"]).to include("specmap_native")
  end
end
