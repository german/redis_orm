class ExpireUser < RedisOrm::Base
  property :name, String

  expire 10.minutes
  
  has_many :articles
  has_one :profile
end
