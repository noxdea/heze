# frozen_string_literal: true

require_relative "lib/heze/version"

Gem::Specification.new do |spec|
  spec.name = "heze"
  spec.version = Heze::VERSION
  spec.authors = ["Yudai Takada"]
  spec.email = ["t.yudai92@gmail.com"]

  spec.summary = "Native Markdown and SVG previewer"
  spec.description = "Render Markdown and static SVG previews with the Zaniah renderer."
  spec.homepage = "https://github.com/noxdea/heze"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["source_code_uri"] = spec.homepage
  spec.metadata["rubygems_mfa_required"] = "true"

  # Uncomment the line below to require MFA for gem pushes.
  # This helps protect your gem from supply chain attacks by ensuring
  # no one can publish a new version without multi-factor authentication.
  # See: https://guides.rubygems.org/mfa-requirement-opt-in/
  # spec.metadata["rubygems_mfa_required"] = "true"

  # Specify which files should be added to the gem when it is released.
  # The `git ls-files -z` loads the files in the RubyGem that have been added into git.
  gemspec = File.basename(__FILE__)
  spec.files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[Gemfile .gitignore .rspec spec/ .github/])
    end
  end
  spec.bindir = "exe"
  spec.executables = ["heze"]
  spec.require_paths = ["lib"]

  spec.add_dependency "alkaid", "~> 0.1"
  spec.add_dependency "antares", "~> 0.2"
  spec.add_dependency "fiddle", "~> 1.1"
  spec.add_dependency "kramdown", "~> 2.4"
  spec.add_dependency "kramdown-parser-gfm", "~> 1.0"
  spec.add_dependency "kochab", "~> 0.2"
  spec.add_dependency "menkar", "~> 0.1"
  spec.add_dependency "okab", "~> 0.2.1"
  spec.add_dependency "zaniah", ">= 0.10.0", "< 0.13"

  # For more information and examples about making a new gem, check out our
  # guide at: https://guides.rubygems.org/make-your-own-gem/
end
