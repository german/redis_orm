require 'spec_helper.rb'

describe "redis keys" do
  it "keep their names (existing data must stay readable)" do
    user = User.create(first_name: "Robert", last_name: "Plant", age: 30)
    comment = Comment.create(text: "hi")
    user.comments << comment
    profile = Profile.create(title: "bio")
    user.profile = profile
    sortable = SortableUser.create(name: "Abe", age: 30)

    expect($redis.keys("*")).to include(
      "user:#{user.id}", "user:ids", "user:id",
      "user:first_name:Robert", "user:first_name:Robert:last_name:Plant", "user:age:30",
      "user:#{user.id}:comments", "comment:#{comment.id}:user",
      "user:#{user.id}:comments:moderated:false",
      "user:#{user.id}:profile", "profile:#{profile.id}:user", "user:profile:#{profile.id}",
      "sortable_user:name_ids", "sortable_user:age_ids", "sortable_user:age:30:name_ids",
      "sortable_user:name:Abe:age_ids"
    )
    expect($redis.zrange("sortable_user:name_ids", 0, -1)).to eq(["Abe\0#{sortable.id}"])
  end

  describe "key_prefix" do
    before(:all) do
      unless defined?(GammaItem)
        Object.const_set(:GammaItem, Class.new(RedisOrm::Base)).class_eval do
          self.key_prefix = "gamma_custom"
          property :name, String
          index :name
          has_many :comments
        end
      end
    end

    it "defaults to the model name" do
      expect(User.key_prefix).to eq("user")
      expect(HasManyModelWithinModule::Brochure.key_prefix).to eq("has_many_model_within_module_brochure")
    end

    it "can be changed per model" do
      item = GammaItem.create(name: "first")
      comment = Comment.create(text: "hi")
      item.comments << comment

      expect($redis.hget("gamma_custom:#{item.id}", "name")).to eq("first")
      expect($redis.zrange("gamma_custom:#{item.id}:comments", 0, -1)).to eq([comment.id.to_s])
      expect($redis.keys("gamma_item*")).to be_empty
      expect(GammaItem.count).to eq(1)
      expect(GammaItem.find_by_name("first")).to eq(item)
      expect(GammaItem.find(item.id).comments.to_a).to eq([comment])
    end
  end

  describe "collisions" do
    it "raise when two models would store records under the same keys" do
      Object.const_set(:Delta, Module.new) unless defined?(Delta)
      Delta.const_set(:Item, Class.new(RedisOrm::Base)).class_eval { property :name, String }
      Object.const_set(:DeltaItem, Class.new(RedisOrm::Base))

      expect { DeltaItem.class_eval { property :name, String } }
        .to raise_error(RedisOrm::Error, /DeltaItem.*Delta::Item.*key_prefix/)
    end

    it "don't happen when a class is defined again under the same name (code reloading)" do
      2.times do
        Object.send(:remove_const, :ReloadedItem) if defined?(ReloadedItem)
        Object.const_set(:ReloadedItem, Class.new(RedisOrm::Base))
        expect { ReloadedItem.class_eval { property :name, String } }.not_to raise_error
      end
    end
  end

  describe "destroy" do
    it "removes association links stored under an :as name" do
      album = Album.create(title: "album")
      photo = Photo.create(image: "front.jpg")
      album.front_photo = photo
      expect($redis.exists?("album:#{album.id}:front_photo")).to be true

      album.destroy

      expect($redis.exists?("album:#{album.id}:front_photo")).to be false
    end

    it "removes belongs_to links stored under an :as name" do
      note = Note.create(body: "note")
      note.owner = User.create(name: "owner")
      expect($redis.exists?("note:#{note.id}:owner")).to be true

      note.destroy

      expect($redis.exists?("note:#{note.id}:owner")).to be false
    end

    it "removes has_many sets stored under an :as name" do
      parent = Comment.create(text: "parent")
      parent.replies = [Comment.create(text: "reply")]
      expect($redis.exists?("comment:#{parent.id}:replies")).to be true

      parent.destroy

      expect($redis.exists?("comment:#{parent.id}:replies")).to be false
    end
  end
end
