# frozen_string_literal: true

require "e2e"
require "specmap/version"

RSpec.describe "attribution on the example Rails app" do
  let(:trace) { E2E.traced_example_run }

  it "carries the payload version" do
    expect(trace["payload_version"]).to eq(Specmap::PAYLOAD_VERSION)
  end

  it "loads the native extension" do
    expect(trace["native_tracer_missing"]).to be(false)
  end

  it "credits lib/tally_blocks.rb to spec/lib/block_runner_first_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/block_runner_first_spec.rb")).to include("lib/tally_blocks.rb")
  end

  it "credits lib/tally_blocks.rb to spec/lib/block_runner_second_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/block_runner_second_spec.rb")).to include("lib/tally_blocks.rb")
  end

  it "credits lib/rate_card.rb to spec/lib/quote_desk_first_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/quote_desk_first_spec.rb")).to include("lib/rate_card.rb")
  end

  it "credits lib/rate_card.rb to spec/lib/quote_desk_second_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/quote_desk_second_spec.rb")).to include("lib/rate_card.rb")
  end

  it "credits lib/thread_work.rb to spec/lib/threaded_report_first_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/threaded_report_first_spec.rb")).to include("lib/thread_work.rb")
  end

  it "credits lib/thread_work.rb to spec/lib/threaded_report_second_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/threaded_report_second_spec.rb")).to include("lib/thread_work.rb")
  end

  it "credits app/models/integrations/airtable.rb to spec/models/integrations/airtable_spec.rb" do
    expect(trace["specs"].fetch("spec/models/integrations/airtable_spec.rb")).to include("app/models/integrations/airtable.rb")
  end

  it "credits lib/retry_first_path.rb to spec/lib/retry_union_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/retry_union_spec.rb")).to include("lib/retry_first_path.rb")
  end

  it "credits lib/retry_second_path.rb to spec/lib/retry_union_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/retry_union_spec.rb")).to include("lib/retry_second_path.rb")
  end

  it "credits lib/spec_loaded_rate.rb to spec/lib/boot_versus_spec_loaded_spec.rb" do
    expect(trace["specs"].fetch("spec/lib/boot_versus_spec_loaded_spec.rb")).to include("lib/spec_loaded_rate.rb")
  end

  it "does not credit a model with no method to its siblings" do
    expect(trace["specs"].fetch("spec/models/integrations/hubspot_spec.rb")).not_to include("app/models/integrations/airtable.rb")
  end

  it "counts a file an initializer loads as boot" do
    expect(trace["root"]).to include("lib/boot_loaded_rate.rb")
  end

  it "does not count a file first loaded inside a spec as boot" do
    expect(trace["root"]).not_to include("lib/spec_loaded_rate.rb")
  end
end
