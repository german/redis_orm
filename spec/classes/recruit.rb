# destroying either one destroys the other side too
class Recruit < RedisOrm::Base
  property :name, String
  has_many :squads, dependent: :destroy
end
