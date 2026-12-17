require 'spec_helper.rb'
require 'stringio'

describe "error handling" do
  before(:all) do
    unless defined?(GuardedThing)
      klass = Class.new(RedisOrm::Base)
      Object.const_set(:GuardedThing, klass)
      klass.class_eval do
        property :name, String
        attr_accessor :halt_save, :halt_destroy

        validates :name, presence: true
        validate :explode, if: -> { name == "explode" }

        before_save { throw :abort if halt_save }
        before_destroy { throw :abort if halt_destroy }

        def explode
          raise "boom in validation"
        end
      end
    end
  end

  describe "#save" do
    it "does not swallow errors raised while validating" do
      expect { GuardedThing.new(name: "explode").save }.to raise_error(RuntimeError, "boom in validation")
      expect(GuardedThing.count).to eq(0)
    end
  end

  describe "#save!" do
    it "returns the record when it was saved" do
      thing = GuardedThing.new(name: "ok")

      expect(thing.save!).to equal(thing)
      expect(thing).to be_persisted
    end

    it "raises RecordInvalid with the record and its messages when invalid" do
      thing = GuardedThing.new(name: "")

      expect { thing.save! }.to raise_error(RedisOrm::RecordInvalid, /Name can't be blank/) { |error|
        expect(error.record).to equal(thing)
      }
      expect(GuardedThing.count).to eq(0)
    end

    it "raises RecordNotSaved when a callback halts" do
      thing = GuardedThing.new(name: "ok")
      thing.halt_save = true

      expect { thing.save! }.to raise_error(RedisOrm::RecordNotSaved) { |error|
        expect(error.record).to equal(thing)
      }
      expect(GuardedThing.count).to eq(0)
    end
  end

  describe ".create!" do
    it "returns the saved record" do
      thing = GuardedThing.create!(name: "ok")

      expect(thing).to be_persisted
      expect(GuardedThing.find(thing.id).name).to eq("ok")
    end

    it "raises RecordInvalid and saves nothing when invalid" do
      expect { GuardedThing.create!(name: "") }.to raise_error(RedisOrm::RecordInvalid)
      expect(GuardedThing.count).to eq(0)
    end
  end

  describe "#destroy!" do
    it "raises RecordNotDestroyed when a callback halts" do
      thing = GuardedThing.create!(name: "ok")
      thing.halt_destroy = true

      expect { thing.destroy! }.to raise_error(RedisOrm::RecordNotDestroyed)
      expect(GuardedThing.count).to eq(1)
    end
  end

  it "has every error inherit from RedisOrm::Error" do
    [
      RedisOrm::NotIndexFound, RedisOrm::RecordNotFound, RedisOrm::TypeMismatchError,
      RedisOrm::ArgumentsMismatch, RedisOrm::RecordInvalid, RedisOrm::RecordNotSaved,
      RedisOrm::RecordNotDestroyed
    ].each { |error_class| expect(error_class.ancestors).to include(RedisOrm::Error, StandardError) }
  end

  describe "#==" do
    it "is false for nil and for records of other models" do
      user = User.create(name: "Robert")

      expect(user == nil).to be false
      expect(user == Comment.create(text: "hi")).to be false
      expect(user == "Robert").to be false
    end
  end

  describe "dynamic finders" do
    it "raises NoMethodError for unknown class methods instead of returning nil" do
      expect { User.no_such_method }.to raise_error(NoMethodError)
    end

    it "reports finders through respond_to?" do
      expect(User.respond_to?(:find_by_first_name)).to be true
      expect(User.respond_to?(:find_all_by_first_name_and_last_name)).to be true
      expect(User.respond_to?(:no_such_method)).to be false
    end

    it "makes has_many proxies report the array methods they delegate" do
      user = User.create(name: "Robert")

      expect(user.comments.respond_to?(:map)).to be true
      expect(user.comments.respond_to?(:no_such_method)).to be false
    end
  end

  describe "RedisOrm.logger" do
    around(:each) do |example|
      original = RedisOrm.logger
      @log = StringIO.new
      RedisOrm.logger = Logger.new(@log)
      example.run
    ensure
      RedisOrm.logger = original
    end

    it "logs values in redis that can't be read as their property's type" do
      user = User.create(name: "Robert")
      $redis.hset(user.__redis_record_key, "created_at", "not a date")

      User.find(user.id)

      expect(@log.string).to include("created_at", "not a date", "DateTime")
    end
  end
end
