# frozen_string_literal: true

require_relative "lib/specmap/version"

Gem::Specification.new do |spec|
  spec.name = "specmap"
  spec.version = Specmap::VERSION
  spec.authors = ["spec-map contributors"]
  spec.summary = "Records which project files each RSpec spec uses"
  spec.description = "The tracer behind specmap: it runs inside the test process and records, for every spec, the project files it used, so a change can be mapped to the specs it can affect."
  spec.homepage = "https://github.com/spec-map/specmap-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 4.0.10"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.files = Dir["lib/**/*.rb", "ext/**/*.{rb,c}", "LICENSE", "README.md"]
  spec.require_paths = ["lib"]
  spec.extensions = ["ext/specmap_native/extconf.rb"]
end
