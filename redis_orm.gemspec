require_relative "lib/redis_orm/version"

Gem::Specification.new do |s|
  s.name = "redis_orm"
  s.version = RedisOrm::VERSION
  s.authors = ["Dmitrii Samoilov"]
  s.email = "germaninthetown@gmail.com"
  s.summary = "ORM for Redis (advanced key-value storage) with ActiveRecord API"
  s.description = "Models stored in Redis hashes, with ActiveModel validations, callbacks and dirty tracking, " \
                  "indices, sortable properties, and belongs_to/has_one/has_many associations."
  s.license = 'MIT'
  s.homepage = "https://github.com/german/redis_orm"
  s.metadata = {
    "source_code_uri" => "https://github.com/german/redis_orm",
    "changelog_uri" => "https://github.com/german/redis_orm/blob/master/CHANGELOG",
    "rubygems_mfa_required" => "true"
  }

  s.required_ruby_version = ">= 3.2"
  s.files = Dir["lib/**/*.{rb,erb}", "README.md", "LICENSE", "CHANGELOG"]
  s.require_paths = ["lib"]
  s.extra_rdoc_files = ["README.md", "LICENSE", "CHANGELOG"]
  s.rdoc_options = ["--line-numbers", "--title", "RedisOrm", "--main", "README.md"]

  s.add_dependency "activemodel", ">= 7.2"
  s.add_dependency "activesupport", ">= 7.2"
  # transactions and pipelines take a block argument (redis-rb 5 API)
  s.add_dependency "redis", ">= 5.0"
end
