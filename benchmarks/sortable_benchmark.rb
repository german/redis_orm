require File.expand_path(File.dirname(__FILE__) + '/../lib/redis_orm')
require 'benchmark'

class User < RedisOrm::Base
  property :name, String
  property :age, Integer
  property :wage, Float
  
  index :name
  index :age
end

class SortableUser < RedisOrm::Base
  property :name, String, :sortable => true
  property :age, Integer, :sortable => true
  property :wage, Float, :sortable => true
  
  index :name
  index :age
end

# the local Redis, in a database of its own: the benchmark empties it before and after running
# (set REDIS_URL to use another server or database)
RedisOrm.redis = Redis.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/15"))
RedisOrm.redis.flushdb

n = 100
Benchmark.bmbm do |x|
  x.report("creating regular user:") { for i in 1..n; User.create(:name => "user#{i}", :age => i, :wage => 100*i); end}
  x.report("creating user w/ sortable attrs:") { for i in 1..n; SortableUser.create(:name => "user#{i}", :age => i, :wage => 100*i); end }
end

Benchmark.bmbm do |x|
  x.report("finding regular users:") { User.find(:all, :limit => 5, :offset => 10) }
  x.report("finding users w/ sortable attrs:") { SortableUser.find(:all, :limit => 5, :offset => 10, :order => [:name, :asc]) }
end

RedisOrm.redis.flushdb
