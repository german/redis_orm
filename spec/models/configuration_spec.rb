require 'spec_helper.rb'

describe "configuration and per-model state" do
  describe "RedisOrm.redis" do
    around(:each) do |example|
      configured, global = RedisOrm.instance_variable_get(:@redis), $redis
      example.run
    ensure
      RedisOrm.redis = configured
      $redis = global
    end

    it "is the connection models use, even when $redis points elsewhere" do
      other_db = Redis.new(host: 'localhost', db: 1)
      other_db.flushdb
      RedisOrm.configure { |config| config.redis = other_db }

      user = User.create(name: "Robert")

      expect(other_db.hget("user:#{user.id}", "name")).to eq("Robert")
      expect($redis.exists?("user:#{user.id}")).to be false
    ensure
      other_db&.flushdb
    end

    it "falls back to $redis when it wasn't configured" do
      RedisOrm.redis = nil

      expect(RedisOrm.redis).to equal($redis)
    end

    it "raises a RedisOrm::Error when there is no connection at all" do
      RedisOrm.redis = nil
      $redis = nil

      expect { RedisOrm.redis }.to raise_error(RedisOrm::Error, /RedisOrm.redis/)
    end
  end

  describe "model definitions" do
    before(:all) do
      unless defined?(AlphaItem)
        # both names collapse to "alpha_item", the key the shared @@properties hash used
        Object.const_set(:Alpha, Module.new)
        Alpha.const_set(:Item, Class.new(RedisOrm::Base)).class_eval { property :from_module, String }
        Object.const_set(:AlphaItem, Class.new(RedisOrm::Base)).class_eval do
          self.key_prefix = "alpha_top_level_item" # their records would collide too (see keys_spec)
          property :top_level, String
        end
      end
    end

    it "are kept per model, even when two models share a model name key" do
      expect(Alpha::Item.properties.map { |p| p[:name] }).to eq([:from_module])
      expect(AlphaItem.properties.map { |p| p[:name] }).to eq([:top_level])
    end

    it "are readable from the model" do
      expect(User.properties.map { |p| p[:name] }).to include(:first_name, :karma)
      expect(User.indices.map(&:name)).to include(:first_name, [:first_name, :last_name])
      expect(User.associations.map { |a| a[:type] }).to include(:has_one, :has_many)
      expect(UuidUser.uses_uuid_as_id?).to be true
      expect(User.uses_uuid_as_id?).to be false
    end
  end

  describe "RedisOrm::Base.model_for" do
    it "finds top-level and namespaced models, preferring an exact class name" do
      expect(RedisOrm::Base.model_for(:article)).to eq(Article)
      expect(RedisOrm::Base.model_for(:brochure)).to eq(HasManyModelWithinModule::Brochure)
      expect(RedisOrm::Base.model_for(:no_such_model)).to be_nil
    end
  end

  describe "uuid ids" do
    it "are 32 lowercase hex characters, different for each record" do
      ids = 3.times.map { UuidUser.create(name: "u").id }

      expect(ids).to all(match(/\A\h{32}\z/))
      expect(ids.uniq.size).to eq(3)
    end
  end
end
