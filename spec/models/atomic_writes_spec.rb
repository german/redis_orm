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

  it "never runs KEYS (it blocks redis while scanning every key)" do
    user = User.create(name: "scan", age: 1)
    user.comments << Comment.create(text: "hi")
    user.update_attributes(name: "scanned")
    User.find(:all, conditions: {name: "scanned"})
    user.destroy

    expect(calls("keys")).to eq(0)
  end
end
