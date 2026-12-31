# frozen_string_literal: true

require "json"
require "specmap/version"

module Specmap
  module Probe
    def self.report
      native = true
      native_error = nil
      begin
        require "specmap_native"
      rescue LoadError => error
        native = false
        native_error = error.message
      end
      {
        "gem_version" => VERSION,
        "payload_version" => PAYLOAD_VERSION,
        "native" => native,
        "native_error" => native_error,
        "load_paths" => load_paths
      }
    end

    def self.load_paths
      spec = Gem.loaded_specs["specmap"]
      spec ? spec.full_require_paths : [File.expand_path("..", __dir__)]
    end

    def self.print
      puts JSON.generate(report)
    end
  end
end
