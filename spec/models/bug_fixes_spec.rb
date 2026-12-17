require 'spec_helper.rb'

# Regression specs for bugs found while reviewing lib/.
# Ids are deliberately arranged so that ids of different models do NOT coincide,
# since several of these bugs were hidden by "user 1 / profile 1 / note 1" setups.
describe "bug fixes" do
  describe "validations" do
    it "are not shared between models" do
      expect(Comment._validators).to be_empty
      expect(Comment.new(text: "no image here").valid?).to be true
    end

    it "run once per model" do
      presence_validators = Photo._validate_callbacks.map(&:filter).grep(ActiveModel::Validations::PresenceValidator)
      expect(presence_validators.size).to eq(1)
    end
  end

  describe "new record id" do
    it "is nil until the record is saved" do
      user = User.new(name: "Robert")
      expect(user.id).to be_nil
      expect(user.persisted?).to be false
    end
  end

  describe "sortable Time, DateTime and Boolean properties" do
    it "orders by Time values, not by the year they start with" do
      late   = SortableEvent.create title: "late",   starts_at: Time.local(2026, 9, 1, 10)
      early  = SortableEvent.create title: "early",  starts_at: Time.local(2026, 1, 1, 10)
      middle = SortableEvent.create title: "middle", starts_at: Time.local(2026, 5, 1, 10)

      expect(SortableEvent.find(:all, order: [:starts_at, :asc])).to eq([early, middle, late])
      expect(SortableEvent.find(:all, order: [:starts_at, :desc])).to eq([late, middle, early])
    end

    it "orders by DateTime values" do
      late  = SortableEvent.create title: "late",  ends_on: DateTime.new(2026, 9, 1)
      early = SortableEvent.create title: "early", ends_on: DateTime.new(2026, 1, 1)

      expect(SortableEvent.find(:all, order: [:ends_on, :asc])).to eq([early, late])
    end

    it "scores true above false" do
      featured = SortableEvent.create title: "featured", featured: true
      plain    = SortableEvent.create title: "plain",    featured: false

      expect($redis.zscore("sortable_event:featured_ids", featured.id)).to eq(1.0)
      expect($redis.zscore("sortable_event:featured_ids", plain.id)).to eq(0.0)
      expect(SortableEvent.find(:all, order: [:featured, :asc])).to eq([plain, featured])
    end
  end

  describe "indices shared by several records" do
    it "keeps other records in a simple index when one record changes its value" do
      robert = User.create first_name: "Robert", last_name: "Pirsig"
      other  = User.create first_name: "Robert", last_name: "Plant"

      robert.update_attribute :first_name, "Bob"

      expect(User.find_all_by_first_name("Robert")).to eq([other])
      expect(User.find_all_by_first_name("Bob")).to eq([robert])
    end

    it "does not wipe values that merely start with the old value" do
      rob    = User.create first_name: "Rob",    last_name: "Halford"
      robert = User.create first_name: "Robert", last_name: "Plant"

      rob.update_attribute :first_name, "Bob"

      expect(User.find_by_first_name("Robert")).to eq(robert)
      expect(User.find_by_first_name_and_last_name("Robert", "Plant")).to eq(robert)
    end

    it "keeps other records in a simple index when one record is destroyed" do
      robert = User.create first_name: "Robert", last_name: "Pirsig"
      other  = User.create first_name: "Robert", last_name: "Plant"

      robert.destroy

      expect(User.find_all_by_first_name("Robert")).to eq([other])
    end

    it "keeps sibling records in an associated index when one of them changes" do
      user = User.create first_name: "Robert"
      c1 = Comment.create text: "first"
      c2 = Comment.create text: "second"
      user.comments << c1
      user.comments << c2

      c1.update_attribute :moderated, true

      expect(user.comments.find(:all, conditions: {moderated: false})).to eq([c2])
      expect(user.comments.find(:all, conditions: {moderated: true})).to eq([c1])
    end

    it "saves changes to a record whose belongs_to association uses :as" do
      parent = Comment.create text: "parent"
      reply  = Comment.create text: "reply"
      parent.replies = [reply]

      reply.update_attribute :moderated, true

      expect(Comment.find(reply.id).moderated).to be true
    end
  end

  describe "sortable String properties" do
    before(:each) do
      @dan = SortableUser.create name: "Daniel", age: 26, wage: 40000.0
      @abe = SortableUser.create name: "Abe", age: 30, wage: 100000.0
      @michael = SortableUser.create name: "Michael", age: 25, wage: 60000.0
    end

    it "does not duplicate entries when an unrelated property is updated" do
      @dan.update_attribute :address, "Seattle"

      expect($redis.zcard("sortable_user:name_ids")).to eq(SortableUser.count)
      expect(SortableUser.find(:all, order: [:name, :asc])).to eq([@abe, @dan, @michael])
    end

    it "removes the old value from index-scoped sorted sets" do
      @abe.update_attribute :name, "Zed"

      expect(SortableUser.find(:all, conditions: {name: "Abe"}, order: [:name, :asc])).to eq([])
      expect($redis.zrange("sortable_user:age:30:name_ids", 0, -1)).to eq(["Zed\0#{@abe.id}"])
    end

    it "removes the record from sortable sets scoped by the old index value" do
      @abe.update_attribute :name, "Zed"

      expect(SortableUser.find(:all, conditions: {name: "Abe"}, order: [:age, :asc])).to eq([])
    end

    it "removes the record from index-scoped sortable keys when destroyed" do
      @abe.destroy

      expect(SortableUser.find(:all, conditions: {age: 30}, order: [:wage, :asc])).to eq([])
      expect(SortableUser.find(:all, conditions: {age: 30}, order: [:name, :asc])).to eq([])
    end

    it "sorts index-scoped sets even when the neighbour is not in that set" do
      SortableUser.create name: "Zed", age: 99
      zoe = SortableUser.create name: "Zoe", age: 30

      expect(SortableUser.find(:all, conditions: {age: 30}, order: [:name, :asc])).to eq([@abe, zoe])
    end
  end

  describe "reference indices (belongs_to/has_one with index: true)" do
    it "finds the owning record by a has_one association" do
      User.create name: "decoy"
      user = User.create name: "owner"
      profile = Profile.create title: "profile"

      user.profile = profile

      expect(User.find(:first, conditions: {profile: profile})).to eq(user)
    end

    it "finds records by a belongs_to association" do
      Note.create body: "decoy"
      note = Note.create body: "mine"
      user = User.create name: "owner"

      note.owner = user

      expect(Note.find(:all, conditions: {owner: user})).to eq([note])
    end

    it "removes the record from the reference index when destroyed" do
      Note.create body: "decoy"
      note = Note.create body: "mine"
      user = User.create name: "owner"
      note.owner = user

      note.destroy

      expect($redis.zcard("note:owner:#{user.id}")).to eq(0)
    end
  end

  describe "has_many assignment" do
    it "keeps the backlink of records that stay associated" do
      article = Article.create(title: "article")
      kept = Category.create(name: "kept")
      dropped = Category.create(name: "dropped")
      added = Category.create(name: "added")
      article.categories << [kept, dropped]

      article.categories = [kept, added]

      expect(kept.articles.to_a).to eq([article])
      expect(added.articles.to_a).to eq([article])
      expect(dropped.articles.to_a).to eq([])
      expect($redis.keys("category:*:article")).to be_empty
    end
  end

  describe "has_many << and = keep both sides in step" do
    it "<< sets the belongs_to backlink of an :as association" do
      parent = Comment.create(text: "parent")
      reply = Comment.create(text: "reply")

      parent.replies << reply

      expect(reply.reply_to).to eq(parent)
    end

    it "treats a self-referential has_many as one-way (it is not its own inverse)" do
      parent = Comment.create(text: "parent")
      reply = Comment.create(text: "reply")
      parent.replies = [reply]
      expect(reply.replies.to_a).to eq([])

      a = User.create(name: "a")
      b = User.create(name: "b")
      c = User.create(name: "c")
      a.friends = [b]
      a.friends << c
      expect(a.friends.map(&:id)).to match_array([b.id, c.id])
      expect(b.friends.to_a).to eq([])
      expect(c.friends.to_a).to eq([])
    end

    it "= replaces the records of an :as association and unlinks the dropped ones" do
      parent = Comment.create(text: "parent")
      dropped = Comment.create(text: "dropped")
      kept = Comment.create(text: "kept")
      parent.replies = [dropped]

      parent.replies = [kept]

      expect(parent.replies.to_a).to eq([kept])
      expect(kept.reply_to).to eq(parent)
      expect(dropped.reply_to).to be_nil
    end

    it "= unlinks dropped records and their index entries" do
      user = User.create(name: "owner")
      dropped = Comment.create(text: "dropped")
      kept = Comment.create(text: "kept")
      user.comments = [dropped, kept]

      user.comments = [kept]

      expect(dropped.user).to be_nil
      expect(kept.user).to eq(user)
      expect(user.comments.find(:all, conditions: {moderated: false})).to eq([kept])
    end

    it "<< moves a record that belonged to another owner" do
      old_owner = User.create(name: "old")
      new_owner = User.create(name: "new")
      comment = Comment.create(text: "moving")
      old_owner.comments << comment

      new_owner.comments << comment

      expect(old_owner.comments.to_a).to eq([])
      expect(new_owner.comments.to_a).to eq([comment])
      expect(comment.user).to eq(new_owner)
    end

    it "<< and = leave the same state" do
      by_push = Article.create(title: "<<")
      by_assignment = Article.create(title: "=")
      push_category = Category.create(name: "push")
      assign_category = Category.create(name: "assign")

      by_push.categories << push_category
      by_assignment.categories = [assign_category]

      expect(push_category.articles.to_a).to eq([by_push])
      expect(assign_category.articles.to_a).to eq([by_assignment])
    end
  end

  describe "destroy unlinks associated records under their :as names" do
    # x <- g <- p <- r: each comment is a reply to the one before
    def thread
      x, g, p, r = %w[x g p r].map { |text| Comment.create(text: text) }
      x.replies << g
      g.replies << p
      p.replies << r
      [x, g, p, r]
    end

    it "removes a destroyed reply from its parent's :as list" do
      _x, g, p, r = thread

      r.destroy

      expect(p.replies.count).to eq(0)
      expect(Comment.find(p.id).reply_to.id).to eq(g.id)
    end

    it "clears the :as link of records that pointed to the destroyed one" do
      _x, _g, p, r = thread

      p.destroy

      expect(RedisOrm.redis.exists?("comment:#{r.id}:reply_to")).to be(false)
      expect(Comment.find(r.id).reply_to).to be_nil
    end

    it "leaves links that point to other records alone" do
      x, g, p, _r = thread

      p.destroy

      # g is p's parent: g loses p as a reply but keeps its own parent
      expect(g.replies.count).to eq(0)
      expect(Comment.find(g.id).reply_to.id).to eq(x.id)
    end
  end

  describe "destroy unlinks polymorphic belongs_to" do
    it "clears the link of a has_one's record" do
      giftcard = Giftcard.create(title: "gift")
      item = CatalogItem.create(title: "item")
      item.resource = giftcard

      giftcard.destroy

      expect(CatalogItem.find(item.id).resource).to be_nil
      expect($redis.exists?("catalog_item:#{item.id}:resource_type")).to be(false)
      expect($redis.exists?("catalog_item:#{item.id}:resource_id")).to be(false)
    end

    it "clears the links of a has_many's records" do
      country = Country.create(name: "Ukraine")
      person = Person.create(name: "Dmytro")
      person.location = country

      country.destroy

      # (a stale link would read as nil too, since its record is gone: check the keys)
      expect(Person.find(person.id).location).to be_nil
      expect($redis.exists?("person:#{person.id}:location_type")).to be(false)
      expect($redis.exists?("person:#{person.id}:location_id")).to be(false)
    end

    it "leaves a link to another model with the same id alone" do
      giftcard = Giftcard.create(title: "gift")
      book = Book.create(title: "book")
      expect(book.id).to eq(giftcard.id) # each model counts its own ids

      item = CatalogItem.create(title: "item")
      item.resource = book
      # a stale link from the giftcard (the setters keep both sides in step, so it's written by hand)
      $redis.set("giftcard:#{giftcard.id}:catalog_item", item.id)

      giftcard.destroy

      expect(CatalogItem.find(item.id).resource).to eq(book)
    end
  end

  describe "polymorphic belongs_to as the other side of has_many/has_one" do
    it "<< sets the polymorphic link" do
      country = Country.create(name: "Ukraine")
      person = Person.create(name: "Dmytro")

      country.people << person

      expect(Person.find(person.id).location).to eq(country)
    end

    it "remove clears the polymorphic link" do
      country = Country.create(name: "Ukraine")
      person = Person.create(name: "Dmytro")
      person.location = country

      country.people.remove(person)

      expect($redis.exists?("person:#{person.id}:location_id")).to be(false)
      expect(Person.find(person.id).location).to be_nil
    end

    it "has_one= sets and clears the polymorphic link" do
      giftcard = Giftcard.create(title: "gift")
      item = CatalogItem.create(title: "item")

      giftcard.catalog_item = item
      expect(CatalogItem.find(item.id).resource).to eq(giftcard)

      giftcard.catalog_item = nil
      expect($redis.exists?("catalog_item:#{item.id}:resource_id")).to be(false)
    end

    it "moving the record to another owner leaves the old owner's list" do
      city = City.create(name: "Kyiv")
      country = Country.create(name: "Ukraine")
      person = Person.create(name: "Dmytro")
      city.people << person

      country.people << person

      expect(city.people.count).to eq(0)
      expect(Person.find(person.id).location).to eq(country)
    end
  end

  describe "has_many of a model inside a module" do
    before(:all) do
      unless defined?(Epsilon)
        Object.const_set(:Epsilon, Module.new)
        Epsilon.const_set(:Task, Class.new(RedisOrm::Base)).class_eval do
          property :done, RedisOrm::Boolean, default: false
          index :done
          belongs_to :board # Epsilon::Board, whose singular model name is "epsilon_board"
        end
        Epsilon.const_set(:Board, Class.new(RedisOrm::Base)).class_eval do
          property :name, String
          has_many :tasks # Epsilon::Task, whose plural model name is "epsilon_tasks"
        end
      end
    end

    it "reads the associated records" do
      board = Epsilon::Board.create(name: "board")
      todo = Epsilon::Task.create(done: false)
      board.tasks << todo

      expect(board.tasks.to_a).to eq([todo])
      expect(board.tasks.find(todo.id)).to eq(todo)
    end

    it "finds them by conditions on an index" do
      board = Epsilon::Board.create(name: "board")
      todo = Epsilon::Task.create(done: false)
      done = Epsilon::Task.create(done: true)
      board.tasks << [todo, done]

      expect(board.tasks.find(:all, conditions: {done: true})).to eq([done])
      expect(board.tasks.find(:all, conditions: {done: false})).to eq([todo])
    end

    it "links both sides from either one" do
      board = Epsilon::Board.create(name: "board")
      pushed = Epsilon::Task.create
      assigned = Epsilon::Task.create

      board.tasks << pushed
      assigned.board = board

      expect(Epsilon::Task.find(pushed.id).board).to eq(board)
      expect(board.tasks.map(&:id)).to match_array([pushed.id, assigned.id])
    end

    it "unlinks the records of a destroyed one" do
      board = Epsilon::Board.create(name: "board")
      task = Epsilon::Task.create
      task.board = board # (writes the link from the task side)
      expect($redis.exists?("epsilon_task:#{task.id}:board")).to be(true)

      board.destroy

      expect($redis.exists?("epsilon_task:#{task.id}:board")).to be(false)
    end

    it "reads back a polymorphic link to it" do
      board = Epsilon::Board.create(name: "board")
      item = CatalogItem.create(title: "item")

      item.resource = board

      expect(CatalogItem.find(item.id).resource).to eq(board)
    end
  end

  describe "has_one with :as" do
    before(:all) do
      unless defined?(Landlord)
        Object.const_set(:Landlord, Class.new(RedisOrm::Base)).class_eval do
          property :name, String
          has_one :flat, as: :residence
        end
        Object.const_set(:Flat, Class.new(RedisOrm::Base)).class_eval do
          property :address, String
          belongs_to :landlord
        end
      end
    end

    it "links back, and unlinks the record it replaces" do
      landlord = Landlord.create(name: "owner")
      old_flat = Flat.create(address: "old")
      new_flat = Flat.create(address: "new")

      landlord.residence = old_flat
      expect(Flat.find(old_flat.id).landlord).to eq(landlord)

      landlord.residence = new_flat
      expect(Flat.find(new_flat.id).landlord).to eq(landlord)
      expect($redis.exists?("flat:#{old_flat.id}:landlord")).to be(false)

      landlord.residence = nil
      expect($redis.exists?("flat:#{new_flat.id}:landlord")).to be(false)
    end

    it "leaves the link alone when the model has another association to the same model" do
      # Album has_one :photo, as: :front_photo and has_many :photos: photo.album belongs to the has_many
      album = Album.create(title: "album")
      photo = Photo.create(image: "front.jpg")

      album.front_photo = photo

      expect(Photo.find(photo.id).album).to be_nil
      expect(album.photos.count).to eq(0)
    end

    it "is one-way when it points to its own model" do
      first = Message.create(text: "first")
      reply = Message.create(text: "reply")

      reply.replay_to = first

      expect(Message.find(first.id).replay_to).to be_nil
    end
  end

  describe "Hash properties" do
    it "have string keys, in memory as after reloading" do
      article = ArticleWithComments.create(title: "defaults")

      expected = {'1' => 0, '2' => 0, '3' => 0, '4' => 0, '5' => 0}
      expect(article.rates).to eql(expected)
      expect(ArticleWithComments.find(article.id).rates).to eql(expected)
    end

    it "turn assigned symbol keys into strings, nested ones too" do
      article = ArticleWithComments.new(title: "assigned")
      article.rates = {stars: 5, by: {user: 1}}

      expect(article.rates).to eql({'stars' => 5, 'by' => {'user' => 1}})
    end

    it "don't share the default between records" do
      first = ArticleWithComments.new(title: "first")
      second = ArticleWithComments.new(title: "second")

      first.rates['1'] = 99

      expect(second.rates['1']).to eq(0)
    end
  end

  describe "unlinking associations" do
    it "removes only the unlinked record from the has_many side (belongs_to = nil)" do
      user = User.create name: "owner"
      c1 = Comment.create text: "keep"
      c2 = Comment.create text: "unlink"
      user.comments << c1
      user.comments << c2

      c2.user = nil

      expect(user.comments.map(&:id)).to eq([c1.id])
    end

    it "removes the record from the old owner when reassigned (belongs_to)" do
      Comment.create text: "decoy"
      comment = Comment.create text: "moving"
      old_owner = User.create name: "old"
      new_owner = User.create name: "new"

      comment.user = old_owner
      comment.user = new_owner

      expect(old_owner.comments.to_a).to eq([])
      expect(old_owner.comments.find(:all, conditions: {moderated: false})).to eq([])
      expect(new_owner.comments.to_a).to eq([comment])
    end

    it "adds the record to the new owner even if the owner's id is already in its set" do
      User.create name: "decoy"
      owner = User.create name: "owner"
      Comment.create text: "decoy"
      same_id_as_owner = Comment.create text: "same id as owner"
      comment = Comment.create text: "new"
      expect(same_id_as_owner.id).to eq(owner.id)

      owner.comments << same_id_as_owner
      comment.user = owner

      expect(owner.comments.map(&:id)).to match_array([same_id_as_owner.id, comment.id])
    end

    it "clears the backlink when a has_one is set to nil" do
      user = User.create name: "owner"
      profile = Profile.create title: "profile"
      user.profile = profile

      user.profile = nil

      expect(profile.user).to be_nil
    end

    it "clears the old owner's has_one when a belongs_to is reassigned" do
      old_owner = User.create name: "old"
      new_owner = User.create name: "new"
      profile = Profile.create title: "profile"

      profile.user = old_owner
      profile.user = new_owner

      expect(old_owner.profile).to be_nil
      expect(new_owner.profile).to eq(profile)
      expect(User.find(:all, conditions: {profile: profile})).to eq([new_owner])
    end
  end
end
