# frozen_string_literal: true

module SpecmapTracerEntry
  MINIMUM_RUBY = [4, 0, 10].freeze

  def self.supported_ruby?
    (RUBY_VERSION.split(".").map { |part| part.to_i } <=> MINIMUM_RUBY) >= 0
  end
end

require "specmap/tracer" if SpecmapTracerEntry.supported_ruby?
