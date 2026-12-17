module RedisOrm
  module Associations
    class HasManyProxy
      # +receiver+ is the record that has many +foreign_models+ (user for user.comments)
      def initialize(receiver, foreign_models, options)
        @records = []
        @receiver_instance = receiver
        @reciever_model_name = receiver.model_name.singular # to match association declarations
        @reciever_id = receiver.id
        @receiver_key_prefix = receiver.class.key_prefix
        @foreign_models = foreign_models
        @options = options
        @fetched = false
      end

      attr_reader :receiver_instance

      # the associated model (Comment for user.comments), found even if it's inside a module
      def target_class
        @target_class ||= RedisOrm::Base.model_for(@foreign_models.to_s.singularize, @receiver_instance.class) ||
                          @foreign_models.to_s.singularize.camelize.constantize
      end
      
      def fetch
        ids = RedisOrm.redis.zrevrangebyscore __key__, Time.now.to_f, 0
        @records = target_class.find(ids)
        @fetched = true
      end

      def [](index)
        fetch if !@fetched
        @records[index]
      end
      
      def to_a
        fetch if !@fetched
        @records        
      end

      # user = User.find(1)
      # user.avatars << Avatar.find(23) => user:1:avatars => [23]
      #
      # also links each record back to the receiver (avatar.user, or category.articles for
      # article.categories), with or without :as
      def <<(new_records)
        new_records.to_a.each do |record|
          RedisOrm.redis.zadd(__key__, Time.now.to_f, record.id)
          receiver_instance.set_expire_on_reference_key(__key__)

          record._add_index_entries(index_scope)

          receiver_instance._add_backlink(record, association_name)
        end
        @fetched = false

        # return *self* here so calls could be chained
        self
      end

      # takes +record+ out of the list and drops its link back to the receiver;
      # the record itself stays
      def remove(record)
        return self unless RedisOrm.redis.zrank(__key__, record.id)

        RedisOrm.redis.zrem(__key__, record.id)
        record._remove_index_entries(index_scope)
        # the membership check above ends the recursion for many-to-many links
        receiver_instance._remove_backlink(record, association_name)
        @fetched = false
        self
      end

      # what *user.comments = [...]* does: records no longer in the list are removed (and unlinked),
      # then all of +records+ are added, like with <<
      def replace(records)
        records = records.to_a
        kept_ids = records.map { |record| record.id.to_s }
        to_a.reject { |record| kept_ids.include?(record.id.to_s) }.each { |record| remove(record) }
        self << records
      end

      # with :limit, :offset, :order (:asc/:desc, by the time records were added) or :conditions;
      # without them all records, newest first
      def all(options = {})
        return to_a unless options.is_a?(Hash) && (options.keys & %i[limit offset order conditions]).any?

        @records = query(options).to_a
        @fetched = true
        @records
      end

      # find(id) (nil unless it's in this list), find(:all | :first | :last, options)
      def find(token = nil, options = {})
        case token
        when String, Integer then target_class.find(token) if RedisOrm.redis.zscore(__key__, token)
        when :all then all(options)
        when :first then query(options).first
        when :last then query(options).last
        end
      end

      # removes the record with +id+, see #remove
      def delete(id)
        record = target_class.find(id)
        record ? remove(record) : RedisOrm.redis.zrem(__key__, id.to_i)
      end

      def count
        RedisOrm.redis.zcard __key__
      end

      # everything else goes to the fetched records (an Array)
      def method_missing(method_name, *args, &block)
        return super unless Array.method_defined?(method_name)

        fetch if !@fetched
        @records.public_send(method_name, *args, &block)
      end

      def respond_to_missing?(method_name, include_private = false)
        Array.method_defined?(method_name) || super
      end

      protected

        # the receiver's association these records are listed under (:comments, or :replies with :as)
        def association_name
          ((@options && @options[:as]) || @foreign_models).to_sym
        end

        # where the receiver keeps index entries of its records, e.g. "user:1:comments"
        def index_scope
          Keys.association(@receiver_key_prefix, @reciever_id, target_class.model_name.plural)
        end

        # helper method
        def __key__
          Keys.association(@receiver_key_prefix, @reciever_id, association_name)
        end

        def query(options)
          Query.new(target_class, ids_key: __key__, index_scope: index_scope, options: options, by_property: false)
        end
    end
  end
end
