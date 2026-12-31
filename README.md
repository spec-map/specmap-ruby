# specmap-ruby

The `specmap` Ruby gem: the tracer that records which project files each RSpec spec uses, so that a change can be mapped to the specs it can affect.

**Status: work in progress.** Nothing is published to RubyGems yet. Build the gem from this checkout with `gem build specmap.gemspec`.

## What it contains

- `lib/specmap/` code that runs inside the test process, loaded for every spec, so it stays dependency-free and cheap: `tracer.rb` (the tracer), `tracer_entry.rb` (loaded through `RUBYOPT=-rspecmap/tracer_entry`), `tracer_rspec.rb` (the RSpec hooks, loaded with `--require specmap/tracer_rspec`), `probe.rb` and `version.rb`.
- `ext/specmap_native/`, a native C extension built when the gem is installed. It needs a C compiler and the Ruby headers. Without them the gem still installs, and the probe reports the tracer as unavailable, so a run falls back to every spec with the reason.
- `Specmap::PAYLOAD_VERSION`, the version of the trace payload the tracer writes. A reader that expects another version must treat the tracer as unavailable.

Requiring `specmap` loads only the version, so listing the gem in a Gemfile changes nothing until the tracer is asked for.

## Probe

`ruby -rspecmap/probe -e 'Specmap::Probe.print'` prints one JSON line: the gem version, the payload version, whether the native extension loaded and, if not, why, and the load paths of the gem. A reader sets those in `RUBYLIB`, because `RUBYOPT=-rspecmap/tracer_entry` is evaluated by every Ruby process, including the `bundle` command, before Bundler has made the gem visible.

## Requirements

- Ruby 4.0.10 or later.
- RSpec. Minitest is not supported.
- macOS (arm64) or Linux.

## Tests

`bin/ci` runs the end-to-end suite. It builds the gem, installs it from the local file into a temporary gem home, and checks the install with a working compiler and with a failing one. Then it copies the example Rails app from the `specmap` repository at a pinned commit (`E2E::EXAMPLE_REF` in `spec/support/e2e.rb`), adds the installed gem and runs real RSpec with the tracer, checking the attribution of each dependency shape: a one-line block run from another file, an endless method, work on another thread, a model with no method, a path taken only on a retry, and a file loaded at boot versus first loaded in a spec.

`bin/ci-linux` repeats the install in a Linux container (`ruby:4.0.10-bookworm` by default, set `SPECMAP_LINUX_IMAGE` to change it), with a working compiler and with a failing one.

It needs Ruby 4.0.10, Docker (the example app uses Postgres, and Linux is checked in a container) and `gh` logged in with access to the `specmap` repository, which is private. The end-to-end tests are the source of truth: see `AGENTS.md`.

## License

MIT. See `LICENSE`.
