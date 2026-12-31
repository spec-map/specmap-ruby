# frozen_string_literal: true

$LOAD_PATH.unshift(File.expand_path("support", __dir__))

RSpec.configure do |config|
  config.order = :defined
  config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }
end
