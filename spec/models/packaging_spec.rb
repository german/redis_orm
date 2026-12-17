require 'spec_helper.rb'
require 'open3'

describe "the gem's entry file" do
  # In a fresh ruby without bundler: bundler loads the gemspec (the Gemfile's *gemspec* line), and the
  # gemspec requires version.rb, so under bundler the constant is there either way. The dependencies are
  # found through this process's load path, since they may be installed only for bundler (vendor/bundle on CI).
  it "defines RedisOrm::VERSION when required on its own" do
    lib = File.expand_path("../../lib", __dir__)
    output, status = Bundler.with_unbundled_env do
      Open3.capture2e({"RUBYLIB" => $LOAD_PATH.join(File::PATH_SEPARATOR)},
                      RbConfig.ruby, "-I", lib, "-e", 'require "redis_orm"; print RedisOrm::VERSION')
    end

    expect(status).to be_success, output
    expect(output).to eq(Gem::Specification.load(File.expand_path("../../redis_orm.gemspec", __dir__)).version.to_s)
  end
end
