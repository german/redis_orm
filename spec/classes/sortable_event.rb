class SortableEvent < RedisOrm::Base
  property :title, String
  property :starts_at, Time, sortable: true
  property :ends_on, DateTime, sortable: true
  property :featured, RedisOrm::Boolean, sortable: true, default: false
end
