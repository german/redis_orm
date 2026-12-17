module RedisOrm
  # Reads records with the options of #all and #find (:conditions, :order, :limit, :offset), for a model
  # (User.all) and for a has_many (user.comments.all) alike. Ids are read from sorted sets:
  #
  # * in the order records were added (scored with the time): all of them ("user:ids", "user:1:comments"),
  #   or, with :conditions, an index ("user:name:Bob", "user:1:comments:moderated:true")
  # * by a sortable property, with :order => [:name, :desc]: "user:name_ids", or within an index
  #   "user:age:30:name_ids" (String values all score 0 and are ordered by their bytes)
  #
  # A unique index holds the one id in a plain string key instead.
  class Query
    # +ids_key+ holds every id in time order; index keys are built under +index_scope+;
    # +by_property+ says whether :order => [property, direction] is supported (has_many keeps no
    # sorted sets per property, so there it orders by time)
    def initialize(model, ids_key:, index_scope:, options: {}, by_property: true)
      @model = model
      @ids_key = ids_key
      @index_scope = index_scope
      @options = options.is_a?(Hash) ? options : {}
      @by_property = by_property
    end

    def to_a
      return [] if limit == 0
      return unique_record if unique_index?

      @model.find(sort_property ? ids_by_property : ids_by_time)
    end

    def first
      with(limit: 1).to_a.first
    end

    # the last record in the requested order: the first one in the reversed order
    def last
      with(limit: 1, order: reversed_order).to_a.first
    end

    private

    def with(changes)
      Query.new(@model, ids_key: @ids_key, index_scope: @index_scope, options: @options.merge(changes),
                by_property: @by_property)
    end

    def redis
      RedisOrm.redis
    end

    def limit
      @options[:limit]&.to_i
    end

    def offset
      @options[:offset].to_i
    end

    # :order is :asc/:desc (by time) or [property, :asc/:desc]
    def direction
      order = @options[:order]
      (order.is_a?(Array) ? order[1] : order).to_s == 'desc' ? :desc : :asc
    end

    def reversed_order
      reversed = direction == :desc ? 'asc' : 'desc'
      @options[:order].is_a?(Array) ? [@options[:order].first, reversed] : reversed
    end

    # the name of the property to sort by, if any
    def sort_property
      @options[:order].first.to_s if @by_property && @options[:order].is_a?(Array)
    end

    def string_property?
      @model.properties.any? do |prop|
        prop[:name].to_s == sort_property && prop[:class].eql?("String") && prop[:options][:sortable]
      end
    end

    def ids_by_property
      key = Keys.sortable(index_key || @index_scope, sort_property)
      return range_by_score(key, "-inf", "+inf") unless string_property?

      # all members score 0, so their rank is their place in byte order
      stop = limit ? offset + limit - 1 : -1
      members = direction == :desc ? redis.zrevrange(key, offset, stop) : redis.zrange(key, offset, stop)
      members.map { |member| Keys.sortable_member_id(member) }
    end

    def ids_by_time
      range_by_score(index_key || @ids_key, 0, Time.now.to_f)
    end

    def range_by_score(key, min, max)
      window = [offset, limit || -1]
      if direction == :desc
        redis.zrevrangebyscore(key, max, min, limit: window)
      else
        redis.zrangebyscore(key, min, max, limit: window)
      end
    end

    # :conditions, with records given for a belongs_to index replaced by their ids
    def conditions
      given = @options[:conditions]
      return unless given.is_a?(Hash) && !given.empty?

      given.to_h { |name, value| [name.to_sym, value.respond_to?(:model_name) ? value.id : value] }
    end

    def index
      return @index if defined?(@index)

      @index = conditions && (@model.find_indices(conditions.keys, first: true) || raise(NotIndexFound))
    end

    def index_key
      return unless index

      pairs = Array(index.name).map { |name| [name, conditions[name.to_sym]] }
      Keys.index(@index_scope, pairs, case_insensitive: index.options[:case_insensitive])
    end

    def unique_index?
      index && index.options[:unique]
    end

    def unique_record
      [@model.find(redis.get(index_key))].compact
    end
  end
end
