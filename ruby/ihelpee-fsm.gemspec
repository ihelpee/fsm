# frozen_string_literal: true

require_relative 'lib/ihelpee_fsm/version'

Gem::Specification.new do |spec|
  spec.name = 'ihelpee-fsm'
  spec.version = IhelpeeFsm::VERSION
  spec.authors = ['Alex Gotardi']
  spec.email = ['alexgotardi@gmail.com']
  spec.metadata = {
    'homepage_uri' => 'https://github.com/ihelpee/fsm',
    'source_code_uri' => 'https://github.com/ihelpee/fsm',
    'github_user' => 'alexgotardi'
  }

  spec.summary = 'Ruby implementation of the fsm state machine'
  spec.description = <<~DESC
    Ruby implementation of the fsm state machine. Reads the language-neutral
    specification in spec/ and must pass the contract tests in contracts/.
  DESC
  spec.homepage = 'https://github.com/ihelpee/fsm'
  spec.license = 'Apache-2.0'
  spec.required_ruby_version = '>= 3.0'

  spec.files = Dir['lib/**/*.rb'] + ['README.md']
  spec.require_paths = ['lib']

  spec.add_development_dependency 'minitest', '~> 5.0'
  spec.add_development_dependency 'rake', '~> 13.0'
end