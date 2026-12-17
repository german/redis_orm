require 'spec_helper.rb'

describe "expire record after specified time" do
  def ttl(key)
    RedisOrm.redis.ttl(key)
  end

  # a TTL of about +duration+ (allowing for the time the spec takes)
  def be_about(duration)
    be_between(duration.to_i - 60, duration.to_i)
  end

  describe "class method *expire*" do
    it "sets the TTL on the record" do
      euser = ExpireUser.create name: "Ghost rider"
      expect(ttl(euser.__redis_record_key)).to be_about(10.minutes)
    end

    it "sets it only when the :if condition holds" do
      euser = ExpireUserWithPredicate.create name: "Ghost rider"
      expect(ttl(euser.__redis_record_key)).to be_about(10.minutes)

      euser2 = ExpireUserWithPredicate.create name: "Ghost rider", persist: true
      expect(ttl(euser2.__redis_record_key)).to eq(-1)
    end

    describe "given a time (expire 10.minutes.from_now)" do
      let(:log) { StringIO.new }

      around do |example|
        original = RedisOrm.logger
        RedisOrm.logger = Logger.new(log)
        example.run
      ensure
        RedisOrm.logger = original
      end

      # it's evaluated once, when the class is loaded: what's left of it then is the TTL of every record
      it "reads it as the time left then, and warns" do
        model = stub_const("ExpireAtUser", Class.new(RedisOrm::Base))
        model.class_eval do
          property :name, String
          expire 10.minutes.from_now
        end

        euser = model.create(name: "Ghost rider")
        expect(ttl(euser.__redis_record_key)).to be_about(10.minutes)
        expect(log.string).to include("give the duration instead")
      end
    end

    it "raises ArgumentError for a TTL that isn't positive" do
      model = stub_const("ExpireNowUser", Class.new(RedisOrm::Base))
      expect { model.expire(0) }.to raise_error(ArgumentError)
      expect { model.expire(1.minute.ago) }.to raise_error(ArgumentError)
    end
  end

  describe "*expire_in* (overrides the class's *expire*)" do
    it "takes a duration" do
      euser = ExpireUser.create name: "Ghost rider", expire_in: 50.minutes
      expect(ttl(euser.__redis_record_key)).to be_about(50.minutes)
    end

    it "takes seconds, also as a string (from form params)" do
      expect(ttl(ExpireUser.create(name: "a", expire_in: 3000).__redis_record_key)).to be_about(50.minutes)
      expect(ttl(ExpireUser.create(name: "b", expire_in: "3000").__redis_record_key)).to be_about(50.minutes)
    end

    it "takes the time to expire at" do
      euser = ExpireUser.create name: "Ghost rider", expire_in: 50.minutes.from_now
      expect(ttl(euser.__redis_record_key)).to be_about(50.minutes)

      zoned = ExpireUser.create name: "Zoned rider", expire_in: 50.minutes.from_now.in_time_zone("Tokyo")
      expect(ttl(zoned.__redis_record_key)).to be_about(50.minutes)
    end

    it "raises ArgumentError, saving nothing, for a time that has passed or a TTL that isn't positive" do
      expect { ExpireUser.create name: "late", expire_in: 1.minute.ago }.to raise_error(ArgumentError)
      expect { ExpireUser.create name: "zero", expire_in: 0 }.to raise_error(ArgumentError)
      expect(ExpireUser.count).to eq(0)
    end
  end

  it "should also create expirable key when record has associated records" do
    euser = ExpireUser.create name: "Ghost rider"
    expect(ttl(euser.__redis_record_key)).to be_about(10.minutes)

    profile = Profile.create title: "Profile for ghost rider", name: "Ghost Rider"
    articles = [Article.create(title: "article1", karma: 1), Article.create(title: "article2", karma: 2)]

    euser.profile = profile
    expect(euser.profile).to eq(profile)
    expect(RedisOrm.redis.get("expire_user:1:profile").to_i).to eq(profile.id)
    expect(ttl("expire_user:1:profile")).to be_about(10.minutes)

    euser.articles = articles
    expect(RedisOrm.redis.zrange("expire_user:1:articles", 0, -1)).to match_array(articles.map { |a| a.id.to_s })
    expect(ttl("expire_user:1:articles")).to be_about(10.minutes)
  end

  it "should also create expirable key when record has associated records (class with predicate expiry)" do
    euser2 = ExpireUserWithPredicate.create name: "Ghost rider", persist: false
    expect(ttl(euser2.__redis_record_key)).to be_about(10.minutes)

    profile = Profile.create title: "Profile for ghost rider", name: "Ghost Rider"
    articles = [Article.create(title: "article1", karma: 1), Article.create(title: "article2", karma: 2)]

    euser2.profile = profile
    expect(euser2.profile).to eq(profile)
    expect(RedisOrm.redis.get("expire_user_with_predicate:1:profile").to_i).to eq(profile.id)
    expect(ttl("expire_user_with_predicate:1:profile")).to be_about(10.minutes)

    euser2.articles << articles
    expect(RedisOrm.redis.zrange("expire_user_with_predicate:1:articles", 0, -1)).to match_array(articles.map { |a| a.id.to_s })
    expect(ttl("expire_user_with_predicate:1:articles")).to be_about(10.minutes)
  end
end
