module RedisOrm
  module Associations
    class HasManyProxy
      include HasManyHelper
      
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
        @target_class ||= RedisOrm::Base.model_for(@foreign_models.to_s.singularize) ||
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

          record.get_indices.each do |index|
            save_index_for_associated_record(index, record, index_scope)
          end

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

      def all(options = {})
        if options.is_a?(Hash) && (options[:limit] || options[:offset] || options[:order] || options[:conditions])
          limit = if options[:limit] && options[:offset]
            [options[:offset].to_i, options[:limit].to_i]            
          elsif options[:limit]
            [0, options[:limit].to_i]
          end

          prepared_index = if options[:conditions] && options[:conditions].is_a?(Hash)
            properties = options[:conditions].collect{|key, value| key}

            index = target_class.find_indices(properties, :first => true)

            raise NotIndexFound if !index

            construct_prepared_index(index, options[:conditions])
          else
            __key__
          end

          @records = []

          # to DRY things up I use here check for index but *else* branch also imply that the index might have be used
          # since *prepared_index* vary whether options[:conditions] are present or not
          if index && index.options[:unique]
            id = RedisOrm.redis.get prepared_index
            @records << target_class.find(id)
          else
            ids = if options[:order].to_s == 'desc'
              RedisOrm.redis.zrevrangebyscore(prepared_index, Time.now.to_f, 0, limit: limit)
            else
              RedisOrm.redis.zrangebyscore(prepared_index, 0, Time.now.to_f, limit: limit)
            end
            arr = target_class.find(ids)
            @records += arr
          end
          @fetched = true
          @records
        else
          fetch if !@fetched
          @records
        end
      end

      def find(token = nil, options = {})
        if token.is_a?(String) || token.is_a?(Integer)
          record_id = RedisOrm.redis.zrank(__key__, token.to_i)
          if record_id
            @fetched = true
            @records = target_class.find(token)
          else
            nil
          end
        elsif token == :all
          all(options)
        elsif token == :first
          all(options.merge({:limit => 1}))[0]
        elsif token == :last
          reversed = options[:order] == 'desc' ? 'asc' : 'desc'
          all(options.merge({limit: 1, order: reversed}))[0]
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

        # "article:1:comments:moderated:true"
        def construct_prepared_index(index, conditions_hash)
          # in order not to depend on order of keys in *:conditions* hash we rather interate over the index itself
          # and find corresponding values in *:conditions* hash
          pairs = Array(index.name).map { |key| [key, conditions_hash[key]] }
          Keys.index(index_scope, pairs, case_insensitive: index.options[:case_insensitive])
        end
    end
  end
end
