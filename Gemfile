# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in lutaml-xsd.gemspec
gemspec

gem "base64"
gem "canon"
gem "fiddle"
# Pinned: leptris 1.9.449-456 carries a block=restriction
# substitution false-reject (elemT058/elemT071; leptris-rs#92) —
# the ride battery fails 37/39 on it. Lift when #92 ships.
gem "leptris", "1.9.448.0"
gem "liquid"
gem "rake"
gem "rexml"
gem "rspec"
gem "rubocop"
gem "rubocop-performance"

# The `lutaml-xsd serve` playground server: WEBrick loads lazily inside
# the command and stays out of the gemspec — an optional tooling
# dependency, never a runtime requirement.
gem "webrick"
