module RedisOrm
  module Associations
    module HasManyHelper
      private  
      # +scope+ is the association's key, e.g. "user:1:comments" => "user:1:comments:moderated:false"
      def save_index_for_associated_record(index, record, scope)
        pairs = Array(index.name).map { |index_part| [index_part, record.public_send(index_part.to_sym)] }
        index_name = Keys.index(scope, pairs, case_insensitive: index.options[:case_insensitive])

        if index.options[:unique]
          RedisOrm.redis.set(index_name, record.id)
        else
          RedisOrm.redis.zadd(index_name, Time.now.to_f, record.id)
        end
      end
    end
  end
end
