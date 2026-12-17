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
        ids = WriteBatch.members_newest_first(__key__)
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
      # article.categories), with or without :as. All of it is written in one MULTI/EXEC.
      def <<(new_records)
        WriteBatch.run do
          new_records.to_a.each do |record|
            WriteBatch.writer.zadd(__key__, Time.now.to_f, record.id)
            receiver_instance.set_expire_on_reference_key(__key__)

            record._add_index_entries(index_scope)

            receiver_instance._add_backlink(record, association_name)
          end
        end

        # return *self* here so calls could be chained
        self
      ensure
        @fetched = false # fetched again next time, also if it failed
      end

      # takes +record+ out of the list and drops its link back to the receiver;
      # the record itself stays
      def remove(record)
        WriteBatch.run do
          # (seeing the writes of the batch, this check ends the recursion for many-to-many links)
          if WriteBatch.member?(__key__, record.id)
            WriteBatch.writer.zrem(__key__, record.id)
            record._remove_index_entries(index_scope)
            receiver_instance._remove_backlink(record, association_name)
          end
        end
        self
      ensure
        @fetched = false
      end

      # what *user.comments = [...]* does: records no longer in the list are removed (and unlinked),
      # then all of +records+ are added, like with <<; in one MULTI/EXEC
      def replace(records)
        records = records.to_a
        kept_ids = records.map { |record| record.id.to_s }
        WriteBatch.run do
          to_a.reject { |record| kept_ids.include?(record.id.to_s) }.each { |record| remove(record) }
          self << records
        end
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
        when String, Integer then target_class.find(token) if WriteBatch.member?(__key__, token)
        when :all then all(options)
        when :first then query(options).first
        when :last then query(options).last
        end
      end

      # removes the record with +id+, see #remove
      def delete(id)
        record = target_class.find(id)
        record ? remove(record) : WriteBatch.writer.zrem(__key__, id.to_i)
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
