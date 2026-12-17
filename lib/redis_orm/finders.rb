module RedisOrm
  # Reading records: find, all, first, last, count and the dynamic finders (find_by_name, ...).
  # Every way of listing records goes through RedisOrm::Query.
  module Finders
    extend ActiveSupport::Concern

    # find_by_first_name("Robert"), find_all_by_first_name_and_last_name("Robert", "Plant")
    DYNAMIC_FINDER = /\Afind_(all_)?by_(\w+)\z/

    class_methods do
      def count
        RedisOrm.redis.zcard(Keys.ids(key_prefix)).to_i
      end

      def all(options = {})
        query(options).to_a
      end

      def first(options = {})
        find(:first, options)
      end

      def last(options = {})
        find(:last, options)
      end

      # find(1), find([1, 2]), find(:all | :first | :last, options)
      def find(*args)
        token = args.first
        options = args.last.is_a?(Hash) ? args.last : {}

        case token
        when Array then find_many(token)
        when nil then nil
        when :all then all(options)
        when :first then query(options).first
        when :last then query(options).last
        else
          find_many([token]).first
        end
      end

      def find!(*args)
        find(*args) || raise(RecordNotFound)
      end

      # the first index that covers exactly +properties+ (in any order); all of them unless +first+
      def find_indices(properties, options = {})
        properties = properties.map(&:to_sym)
        method_name = options[:first] ? :detect : :select

        indices.public_send(method_name) do |index|
          if index.name.is_a?(Array) && index.name.size == properties.size
            # check the elements not taking into account their order
            (index.name & properties).size == properties.size
          elsif !index.name.is_a?(Array) && properties.size == 1
            index.name == properties[0]
          end
        end
      end

      def construct_prepared_index(index, conditions_hash)
        # in order not to depend on order of keys in *:conditions* hash we rather interate over
        # the index itself and find corresponding values in *:conditions* hash
        if index.name.is_a?(Array)
          index.name.each do |key|
            # raise if User.find_by_firstname_and_castname => there's no *castname* in User's properties
            raise ArgumentsMismatch if !properties.detect{|p| p[:name] == key.to_sym}
          end
        end

        pairs = Array(index.name).map { |key| [key, conditions_hash[key]] }
        Keys.index(key_prefix, pairs, case_insensitive: index.options[:case_insensitive])
      end

      def method_missing(method_name, *args, &block)
        match = DYNAMIC_FINDER.match(method_name.to_s)
        return super unless match

        names = match[2].split('_and_')
        raise ArgumentsMismatch if names.size != args.size

        records = query(conditions: names.map(&:to_sym).zip(args).to_h)
        match[1] ? records.to_a : records.first
      end

      def respond_to_missing?(method_name, include_private = false)
        DYNAMIC_FINDER.match?(method_name.to_s) || super
      end

      private

      def query(options)
        Query.new(self, ids_key: Keys.ids(key_prefix), index_scope: key_prefix, options: options)
      end

      # the records with +ids+ that exist, in that order; their hashes are read in one round trip
      def find_many(ids)
        ids = ids.compact
        return [] if ids.empty?

        hashes = RedisOrm.redis.pipelined do |pipeline|
          ids.each { |id| pipeline.hgetall(Keys.record(key_prefix, id)) }
        end
        ids.zip(hashes).filter_map { |id, hash| new(hash, id, true) unless hash.nil? || hash.empty? }
      end
    end
  end
end
