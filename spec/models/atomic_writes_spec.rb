require File.dirname(File.expand_path(__FILE__)) + '/../spec_helper.rb'

# save and destroy send their writes together in one MULTI/EXEC, so a failure halfway
# leaves the record as it was instead of half written
describe "Atomic writes" do
  # how many times redis ran +command+ since the stats were reset (counted by the server)
  def calls(command)
    RedisOrm.redis.info("commandstats").dig(command, "calls").to_i
  end

  before { RedisOrm.redis.config(:resetstat) }

  it "stores all properties with one HSET, inside one MULTI/EXEC" do
    User.create(name: "german", first_name: "Dmytro", age: 30, wage: 10.5)

    expect(calls("hset")).to eq(1)
    expect(calls("multi")).to eq(1)
    expect(calls("exec")).to eq(1)
  end

  it "writes nothing when a create fails halfway" do
    allow_any_instance_of(User).to receive(:_save_new_indices).and_raise("boom")

    expect { User.create(name: "half") }.to raise_error("boom")

    expect(User.count).to eq(0)
    expect(RedisOrm.redis.exists?("user:1")).to be(false)
  end

  it "keeps the id of a created record when redis fails one command of the transaction" do
    # redis runs the rest of a MULTI when one command fails, so the record is stored
    $redis.set("sortable_user:name_ids", "not a sorted set")

    record = SortableUser.new(name: "stored")
    expect { record.save }.to raise_error(Redis::WrongTypeError)

    expect(record).to be_persisted
    expect(SortableUser.find(record.id).name).to eq("stored")
  end

  it "keeps the stored record and its indices when an update fails halfway" do
    user = User.create(name: "old", age: 30)
    allow(user).to receive(:_save_new_indices).and_raise("boom")

    user.name = "new"
    expect { user.save }.to raise_error("boom")

    expect(User.find(user.id).name).to eq("old")
    # (the object in memory still holds the unsaved name, so compare ids)
    expect(User.find_by_name("old")&.id).to eq(user.id)
    expect(User.find_by_name("new")).to be_nil
  end

  it "deletes nothing when a destroy fails halfway" do
    user = User.create(name: "keep")
    allow(user).to receive(:_associated_index_prefixes).and_raise("boom")

    expect { user.destroy }.to raise_error("boom")

    expect(User.find(user.id).name).to eq("keep")
    expect(User.find_by_name("keep")).to eq(user)
    expect(User.count).to eq(1)
  end

  describe "through associations" do
    # stored ids, read back from redis rather than from the objects in memory
    def comment_ids(user)
      User.find(user.id).comments.map(&:id)
    end

    def user_id_of(comment)
      Comment.find(comment.id).user&.id
    end

    it "links both sides of << in one MULTI/EXEC" do
      user = User.create(name: "u")
      comment = Comment.create(text: "c")
      RedisOrm.redis.config(:resetstat)

      user.comments << comment

      expect(calls("multi")).to eq(1)
      expect(comment_ids(user)).to eq([comment.id])
      expect(user_id_of(comment)).to eq(user.id)
    end

    it "adds nothing when << fails halfway" do
      user = User.create(name: "u")
      comment = Comment.create(text: "c")
      allow(user).to receive(:_add_backlink).and_raise("boom")

      expect { user.comments << comment }.to raise_error("boom")

      expect(comment_ids(user)).to eq([])
      expect(user_id_of(comment)).to be_nil
    end

    it "keeps the record listed when remove fails halfway" do
      user = User.create(name: "u")
      comment = Comment.create(text: "c")
      user.comments << comment
      allow(user).to receive(:_remove_backlink).and_raise("boom")

      expect { user.comments.remove(comment) }.to raise_error("boom")

      expect(comment_ids(user)).to eq([comment.id])
      expect(user_id_of(comment)).to eq(user.id)
    end

    it "keeps the old records when replacing them fails halfway" do
      user = User.create(name: "u")
      old_comment = Comment.create(text: "old")
      new_comment = Comment.create(text: "new")
      user.comments << old_comment
      allow(user).to receive(:_add_backlink).and_raise("boom")

      expect { user.comments = [new_comment] }.to raise_error("boom")

      expect(comment_ids(user)).to eq([old_comment.id])
      expect(user_id_of(old_comment)).to eq(user.id)
      expect(user_id_of(new_comment)).to be_nil
    end

    it "keeps a belongs_to link where it was when moving it fails halfway" do
      old_user = User.create(name: "old")
      new_user = User.create(name: "new")
      comment = Comment.create(text: "c")
      comment.user = old_user
      # the new user's list gets the comment last, through its <<
      allow(new_user).to receive(:_add_backlink).and_raise("boom")

      expect { comment.user = new_user }.to raise_error("boom")

      expect(user_id_of(comment)).to eq(old_user.id)
      expect(comment_ids(old_user)).to eq([comment.id])
      expect(comment_ids(new_user)).to eq([])
    end

    it "stores no has_one link when setting it fails halfway" do
      user = User.create(name: "u")
      profile = Profile.create(name: "p")
      allow(user).to receive(:_update_reference_index).and_raise("boom")

      expect { user.profile = profile }.to raise_error("boom")

      expect(User.find(user.id).profile).to be_nil
      expect(Profile.find(profile.id).user).to be_nil
    end

    it "keeps the links of a record whose destroy fails after unlinking them" do
      user = User.create(name: "u")
      comment = Comment.create(text: "c")
      user.comments << comment
      # runs after the links are dropped
      allow(user).to receive(:_value_indices).and_raise("boom")

      expect { user.destroy }.to raise_error("boom")

      expect(user_id_of(comment)).to eq(user.id)
      expect(comment_ids(user)).to eq([comment.id])
    end

    it "destroys records that destroy each other (dependent: :destroy on both sides) once, in one MULTI/EXEC" do
      squad = Squad.create(name: "s")
      squad.recruits << Recruit.create(name: "a")
      squad.recruits << Recruit.create(name: "b")
      RedisOrm.redis.config(:resetstat)

      # each destroy sees that the records destroyed before it are no longer listed
      squad.destroy

      expect(Squad.count).to eq(0)
      expect(Recruit.count).to eq(0)
      expect(calls("multi")).to eq(1)
      # all that's left are the id counters
      expect(RedisOrm.redis.keys("squad:*") + RedisOrm.redis.keys("recruit:*")).to contain_exactly("squad:id", "recruit:id")
    end

    it "sets the expire_in TTL of create together with the record" do
      profile = Profile.create(name: "p")
      # assigning the profile runs after the record is saved
      allow_any_instance_of(User).to receive(:_update_reference_index).and_raise("boom")

      expect { User.create(name: "temp", expire_in: 100, profile: profile) }.to raise_error("boom")

      key = User.find_by_name("temp").__redis_record_key
      expect(RedisOrm.redis.ttl(key)).to be_between(1, 100)
    end
  end

  it "never runs KEYS (it blocks redis while scanning every key)" do
    user = User.create(name: "scan", age: 1)
    user.comments << Comment.create(text: "hi")
    user.update_attributes(name: "scanned")
    User.find(:all, conditions: {name: "scanned"})
    user.destroy

    expect(calls("keys")).to eq(0)
  end
end
