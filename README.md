RedisOrm supposed to be *almost* drop-in replacement of ActiveRecord 2.x. It's based on the [Redis](http://redis.io) - advanced key-value store and is work in progress.

Here's the standard model definition:

```ruby
class User < RedisOrm::Base
  property :first_name, String
  property :last_name, String
  
  timestamps
  
  # OR
  # property :created_at, Time
  # property :modified_at, Time
  
  index :last_name
  index [:first_name, :last_name]
  
  has_many :photos
  has_one :profile
  
  after_create :create_mailboxes
  
  def create_mailboxes
    # ...
  end
end
```

## Installing redis_orm

stable release:

```sh
gem install redis_orm
```

or edge version:

```sh
git clone https://github.com/german/redis_orm.git
cd redis_orm
bundle install
```

To run the tests you need a Redis server on localhost, see the Tests section below.

## Setting up a connection to the redis server

Give RedisOrm a connection before using any model, e.g. in *config/initializers/redis_orm.rb* in a Rails app:

```ruby
require 'redis'

RedisOrm.configure do |config|
  config.redis = Redis.new(:host => 'localhost', :port => 6379)
  config.logger = Rails.logger # optional, warnings go to $stderr by default
end
```

Apps that set the global `$redis` variable instead keep working: RedisOrm falls back to it when `RedisOrm.redis` wasn't set.

## Defining a model and specifing properties

To specify properties for your model you should use the following syntax:

```ruby
class User < RedisOrm::Base
  property :first_name, String
  property :last_name, String
  property :created_at, Time
  property :modified_at, Time
end
```

Supported property types:

*  **Integer**

*  **String**

*  **Float**

*  **RedisOrm::Boolean**
    there is no Boolean class in Ruby so it's a special class to store TrueClass or FalseClass objects

*  **Time** or **DateTime**

*  **Array** or **Hash**
  RedisOrm automatically will handle serializing/deserializing arrays and hashes into strings using JSON. Since JSON has no symbols, a Hash property always has string keys: `{stars: 5}` (also as a :default) becomes `{"stars" => 5}` as soon as it's assigned, so a record looks the same before and after it's reloaded
  
Following options are available in property declaration:

*  **:default**

    The default value of the attribute when it's getting saved w/o any.

*  **:sortable**

    if *true* is specified then you could sort records by this property later

*Note* that when you're using :sortable option redis_orm maintains one additional sorted set per attribute (and one per index). Numbers, times and booleans are scored by their value. Strings all get score 0 and are ordered by their bytes, so the order is case-sensitive ("Zed" comes before "abe").

*Upgrading:* versions before 1.0 kept sortable String properties in lists. After upgrading, run `Model.rebuild_sortable_indices!` once for each model with a sortable String property; until then saving such a model raises Redis' WRONGTYPE error (the record itself is still saved, without its sort entry).

## Expiring record after certain period of time

You could expire record stored in Redis by specifying its TTL (a duration, or seconds) invoking *expire* method of the class like this:

```ruby
class PhantomUser < RedisOrm::Base
  property :name, String
  property :persist, RedisOrm::Boolean, :default => true

  expire 15.minutes
end
```

Also you could specify a condition when *expire* would be set on record's key:

```ruby
  expire 15.minutes, :if => Proc.new {|r| !r.persist?}
```

(It used to be written `expire 15.minutes.from_now`, which is still read as 15 minutes, with a warning: the time is taken once, when the class is loaded.)

Also you could override class method *expire* by using *expire_in* key when creating object, with a duration (or seconds) or the time the record should expire at:

```ruby
ExpireUser.create :name => "Ghost record", :expire_in => 50.minutes
ExpireUser.create :name => "Ghost record", :expire_in => Date.tomorrow
```

A TTL that isn't positive (0, or a time that has passed) raises ArgumentError.

## Searching records by the value

Usually it's done via declaring an index and using *:conditions* hash or dynamic finders. For example:

```ruby
class User < RedisOrm::Base
  property :name, String

  index :name
end

User.create :name => "germaninthetown"

# via dynamic finders:
User.find_by_name "germaninthetown" # => found 1 record
User.find_all_by_name "germaninthetown" # => array with 1 record

# via *:conditions* hash:
User.find(:all, :conditions => {:name => "germaninthetown"}) # => array with 1 record
User.all(:conditions => {:name => "germaninthetown"}) # => array with 1 record
```

Dynamic finders work mostly the way they work in ActiveRecord. The only difference is if you didn't specified index or compound index on the attributes you are searching on the exception will be raised. So you should make an initial analysis of model and determine properties that should be searchable.

## Options for #find/#all

To extract all or part of the associated records you could use 4 options:

* :limit

* :offset

* :order

  Either :desc or :asc (default), since records are stored with *Time.now.to_f* scores, by default they could be fetched only in that (or reversed) order. To order a model's records by different property you should (records of a has_many are always ordered by the time they were added):
  
  1. specify *:sortable => true* as option in property declaration
  
  2. specify the property by which you wish to order *:order => [:name, :desc]* or *:order => [:name]* (:asc order is default)
  
* :conditions

  Hash where keys must be equal to the existing property name (there must be index for this property too).

```ruby
# for example we associate 2 photos with the album
@album.photos << Photo.create(:image_type => "image/png", :image => "boobs.png")
@album.photos << Photo.create(:image_type => "image/jpeg", :image => "facepalm.jpg")

@album.photos.all(:limit => 0, :offset => 0) # => []
@album.photos.all(:limit => 1, :offset => 0).size # => 1
@album.photos.all(:limit => 2, :offset => 0) # [...]
@album.photos.all(:limit => 1, :offset => 1, :conditions => {:image_type => "image/png"})
@album.photos.find(:all, :order => "asc")

Photo.find(:first, :order => "desc")
Photo.all(:order => "asc", :limit => 5)
Photo.all(:order => "desc", :limit => 10, :offset => 50)
Photo.all(:order => "desc", :offset => 10, :conditions => {:image_type => "image/jpeg"})

Photo.find(:all, :conditions => {:image => "facepalm.jpg"}) # => [...]
Photo.find(:first, :conditions => {:image => "boobs.png"}) # => [...]
```

## Using UUID instead of numeric id

You could use universally unique identifiers (UUIDs) instead of a monotone increasing sequence of numbers as id/primary key for your models. 

Example of UUID: b57525b09a69012e8fbe001d61192f09. 

To enable UUIDs you should invoke *use_uuid_as_id* class method:

```ruby
class User < RedisOrm::Base
  use_uuid_as_id
  
  property :name, String

  property :created_at, Time
end
```

Ids are random (version 4) UUIDs from Ruby's SecureRandom, without the dashes. Being random, they need no setup in forking servers (Unicorn, Puma workers, Resque, ...). Records are still listed in the order they were created, since that order comes from the time each id was added to "model_name:ids".

## Indices

Indices are used in a different way then they are used in relational databases. In redis_orm they are used to find record by they value rather then to quick access them.

You could add index to any attribute of the model (index also could be compound):

```ruby
class User < RedisOrm::Base
  property :first_name, String
  property :last_name, String

  index :first_name
  index [:first_name, :last_name]
end
```

With index defined for the property (or properties) the id of the saved object is stored in the sorted set with special name, so it could be found later by the value. For example with defined User model from the above code:

```ruby
user = User.new :first_name => "Robert", :last_name => "Pirsig"
user.save

# 2 redis keys are created "user:first_name:Robert" and "user:first_name:Robert:last_name:Pirsig" so we could search records like this:

User.find_by_first_name("Robert")                             # => user
User.find_all_by_first_name("Robert")                         # => [user]
User.find_by_first_name_and_last_name("Robert", "Pirsig")     # => user
User.find_all_by_first_name_and_last_name("Chris", "Pirsig")  # => []
```

Indices on associations are also created/deleted/updated when objects with has_many/belongs_to associations are created/deleted/updated (excerpt from association_indices_test.rb):

```ruby
class Article < RedisOrm::Base
  property :title, String
  has_many :comments
end

class Comment < RedisOrm::Base
  property :body, String
  property :moderated, RedisOrm::Boolean, :default => false
  index :moderated
  belongs_to :article
end

article = Article.create :title => "DHH drops OpenID on 37signals"
comment1 = Comment.create :body => "test"    
comment2 = Comment.create :body => "test #2", :moderated => true

article.comments << [comment1, comment2]

# here besides usual indices for each comment, 2 association indices are created so #find with *:conditions* on comments should work

article.comments.find(:all, :conditions => {:moderated => true})
article.comments.find(:all, :conditions => {:moderated => false})
```

Index definition supports following options:

*  **:unique** Boolean default: false

  If true is specified then value is stored in ordinary key-value structure with index as the key, otherwise the values are added to sorted set with index as the key and *Time.now.to_f* as a score.
  
*  **:case_insensitive** Boolean default: false

  If true is specified then property values are saved downcased (and then are transformed to downcase form when searching). Works for compound indices too.
  
## Associations

RedisOrm provides 3 association types:

* has_one

* has_many

* belongs_to

HABTM association could be emulated with 2 has_many declarations in related models.

### has_many/belongs_to associations

```ruby
class Article < RedisOrm::Base
  property :title, String
  has_many :comments
end

class Comment < RedisOrm::Base
  property :body, String
  belongs_to :article
end

article = Article.create :title => "DHH drops OpenID support on 37signals"
comment1 = Comment.create :body => "test"
comment2 = Comment.create :body => "test #2"

article.comments << [comment1, comment2]

# or rewrite associations
article.comments = [comment1, comment2]

article.comments # => [comment1, comment2]
comment1.article # => article
comment2.article # => article
```

Backlinks are automatically created.

### has_one/belongs_to associations

```ruby
class User < RedisOrm::Base
  property :name, String
  has_one :profile  
end

class Profile < RedisOrm::Base
  property :age, Integer
  
  validates_presence_of :age  
  belongs_to :user
end

user = User.create :name => "Haruki Murakami"
profile = Profile.create :age => 26
user.profile = profile

user.profile # => profile
profile.user # => user
```

Backlink is automatically created, with or without *:as*, and assigning another record (or nil) unlinks the old one. The exception is a model with two associations to the same model: given *has_one :photo, :as => :front_photo* and *has_many :photos* in Album, *photo.album* belongs to the has_many, so *album.front_photo = photo* leaves it alone.

Associations between models inside a module work the same way: in *Shop::Order*, *belongs_to :customer* means *Shop::Customer* if there is one.

### has_many/has_many associations (HABTM)

```ruby
class Article < RedisOrm::Base
  property :title, String
  has_many :categories
end

class Category < RedisOrm::Base
  property :name, String
  has_many :articles
end

article = Article.create :title => "DHH drops OpenID support on 37signals"

cat1 = Category.create :name => "Nature"
cat2 = Category.create :name => "Art"
cat3 = Category.create :name => "Web"

article.categories << [cat1, cat2, cat3]

article.categories # => [cat1, cat2, cat3]
cat1.articles # => [article]
cat2.articles # => [article]
cat3.articles # => [article]
```

Backlinks are automatically created, both with *<<* and with *=*. Assigning replaces the list: records that are left out are unlinked from both sides (the records themselves stay), and *remove* takes out a single record:

```ruby
article.categories = [cat1]    # cat2.articles # => []
article.categories.remove(cat1) # cat1.articles # => []
```

Adding a record that belongs to someone else moves it: after *user2.comments << comment* the comment is gone from *user1.comments* and *comment.user* is *user2*.

### Self-referencing association

```ruby
class User < RedisOrm::Base
  property :name, String
  index :name
  has_many :users, :as => :friends
end

me = User.create :name => "german"
friend1 = User.create :name => "friend1"
friend2 = User.create :name => "friend2"

me.friends << [friend1, friend2]

me.friends # => [friend1, friend2]
friend1.friends # => []
friend2.friends # => []
```

An association is never its own inverse, so self-referencing ones are one-way: *me.friends << friend1* leaves *friend1.friends* alone. Other inverses are still linked, with or without *:as*: given *has_many :comments, :as => :replies* and *belongs_to :comment, :as => :reply_to*, *parent.replies << reply* sets *reply.reply_to* to *parent*.

### Polymorphic associations

Polymorphic associations work the same way they do in ActiveRecord (2 keys are created to store type and id of the record)

```ruby
class CatalogItem < RedisOrm::Base
  property :title, String

  belongs_to :resource, :polymorphic => true
end

class Book < RedisOrm::Base
  property :price, Integer
  property :title, String
  
  has_one :catalog_item
end

class Giftcard < RedisOrm::Base
  property :price, Integer
  property :title, String

  has_one :catalog_item
end

book = Book.create :title => "Permutation City", :author => "Egan Greg", :price => 1529
giftcard = Giftcard.create :title => "Happy New Year!"

ci1 = CatalogItem.create :title => giftcard.title
ci1.resource = giftcard
    
ci2 = CatalogItem.create :title => book.title
ci2.resource = book
```

The other side keeps in step either way: `giftcard.catalog_item = ci1` sets *ci1.resource*, and `country.people << person` sets *person.location* for a `belongs_to :location, :polymorphic => true`.

All associations supports following options:

* *:as* 

  Symbol Association could be accessed by provided name

* *:dependent* 

  Symbol could be either :destroy or :nullify (default value)

### Clearing/reseting associations

You could clear/reset associations by assigning appropriately nil/[] to it:

```ruby
# has_many association
@article.comments << [@comment1, @comment2]
@article.comments.count # => 2
@comment1.article       # => @article

# clear    
@article.comments = []
@article.comments.count # => 0
@comment1.article       # => nil

# belongs_to (same for has_one)
@article.comments << [@comment1, @comment2]
@article.comments.count # => 2
@comment1.article       # => @article
    
# clear
@comment1.article = nil
@article.comments.count # => 1
@comment1.article       # => nil
```

For more examples please check test/associations_test.rb and test/polymorphic_test.rb

## Redis keys

A model's records, indices and associations are stored under keys starting with its key prefix, the model name by default: `user:1`, `user:ids`, `user:first_name:Robert`, `user:1:comments`. RedisOrm::Keys lists every key format.

Two models whose names give the same prefix (`Admin::User` and `AdminUser` are both `admin_user`) would mix their records, so defining the second one raises RedisOrm::Error. Give one of them its own prefix:

```ruby
class AdminUser < RedisOrm::Base
  self.key_prefix = "admin_user_account"
  property :name, String
end
```

Changing the prefix of a model that already has records doesn't move them: they stay under the old keys.

## Validation

RedisOrm includes ActiveModel::Validations. So all well-known validation callbacks are already in. An excerpt from test/validations_test.rb:

```ruby
class Photo < RedisOrm::Base
  property :image, String
  
  validates_presence_of :image
  validates_length_of :image, :in => 7..32
  validates_format_of :image, :with => /\w*\.(gif|jpe?g|png)/
end
```

## Callbacks

RedisOrm uses ActiveModel::Callbacks for save, create, update and destroy:

```ruby
before_save :callback
after_save :callback
around_save :callback
before_create :callback   # the id is not assigned yet, as in ActiveRecord
after_create :callback
before_update :callback
after_update :callback
before_destroy :callback
after_destroy :callback
```

Blocks and conditions work too (`after_save :notify, if: :published?`). A before_* callback can stop the operation with `throw :abort`: #save then returns false (after_save callbacks don't run) and #destroy returns false. Errors raised in callbacks are not rescued. For example:

```ruby
class Comment < RedisOrm::Base
  property :text, String
  
  belongs_to :user

  before_save :trim_whitespaces

  def trim_whitespaces
    self.text = self.text.strip
  end
end
```

## Saving records

When saving object standard ActiveModel's #valid? method is invoked at first. Then appropriate callbacks are run. Then new Hash in Redis is created with keys/values equal to the properties/values of the saving object. 

The object's id is stored in "model_name:ids" sorted set with Time.now.to_f as a score. So records are ordered by created_at time by default. Then record's indices are created/updated.

The writes of one save (the hash, the id, indices, sorted sets, the *expire_in* TTL) are sent together in one MULTI/EXEC, and so are the deletes of one destroy, together with the links it drops on other records and the records it destroys through *dependent: :destroy*. Changing a link (`user.comments << comment`, `comment.user = user`, `user.comments = [...]`, `user.comments.remove(comment)`) is one MULTI/EXEC too, with both sides of the link and the old record's link back. So an error raised while the writes are being prepared (in a callback, say) leaves Redis as it was: nothing is sent. Redis doesn't roll back, though: if one command fails while the transaction runs (e.g. WRONGTYPE), the others still apply.

#save and .create return false / an unsaved record when validations fail or a before_* callback throws :abort. #save! and .create! raise RedisOrm::RecordInvalid (with #record) or RedisOrm::RecordNotSaved instead, and #destroy! raises RedisOrm::RecordNotDestroyed. All errors inherit from RedisOrm::Error.

Values in Redis that can't be read as their property's type (e.g. a malformed date) are replaced by a default and reported through RedisOrm.logger, which logs warnings to $stderr unless you set it, e.g. `RedisOrm.logger = Rails.logger`.

## Atomic increments

Two processes that both read a counter, add to it and save it lose one of the updates. *increment!* and *decrement!* do the addition in Redis instead (HINCRBY, or HINCRBYFLOAT for Floats), so updates made at the same time all count:

```ruby
article.increment!(:karma)     # +1
article.increment!(:karma, 5)
article.decrement!(:karma, 2)
article.karma                  # the value Redis returned after this record's last increment
```

Like ActiveRecord's, they skip validations and callbacks. They work on Integer and Float properties that have no index and aren't sortable: updating those keys needs the old value, which another increment could change in the meantime.

## Dirty

Redis_orm also provides dirty methods to check whether the property has changed and what are these changes. To check it you could use 2 methods: #property_changed? (returns true or false) and #property_changes (returns array with changed values).

## File attachment management with paperclip and redis

[3 simple steps](http://def-end.com/post/6669884103/file-attachment-management-with-paperclip-and-redis) you should follow to manage your file attachments with redis and paperclip.

## Tests

The specs use the Redis server on localhost:6379 and **flush all its data before every example**, so don't point them at a server whose data you need.

```sh
bundle exec rake           # RuboCop, then the specs
bundle exec rake spec      # only the specs
bundle exec rubocop        # only the lint checks

# against the oldest dependency versions the gemspec allows
BUNDLE_GEMFILE=gemfiles/minimum.gemfile bundle install
BUNDLE_GEMFILE=gemfiles/minimum.gemfile bundle exec rake spec
```

## Contributors

[Tatsuya Sato](https://github.com/satoryu)

Copyright © 2011 Dmitrii Samoilov, released under the MIT license

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in
all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
THE SOFTWARE.
