# destroying either one destroys the other side too
class Squad < RedisOrm::Base
  property :name, String
  has_many :recruits, dependent: :destroy
end
