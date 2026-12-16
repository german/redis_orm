require 'active_support/inflector/inflections'
require 'active_support/inflector/transliterate'
require 'active_support/inflector/methods'
require 'active_support/inflections'
require 'active_support/core_ext/string/inflections'

require 'active_support/core_ext/time/acts_like'
require 'active_support/core_ext/time/calculations'
require 'active_support/core_ext/time/conversions'
#require 'active_support/core_ext/time/marshal'
require 'active_support/core_ext/time/zones'

require 'active_support/core_ext/numeric'
require 'active_support/core_ext/time/calculations' # local_time for to_time(:local)
require 'active_support/core_ext/string/conversions' # to_time
require 'active_support/core_ext/hash/keys' # deep_stringify_keys

module RedisOrm
  class << self
    attr_writer :logger, :redis

    #   RedisOrm.configure do |config|
    #     config.redis = Redis.new(url: ENV["REDIS_URL"])
    #     config.logger = Rails.logger
    #   end
    def configure
      yield self
    end

    # the connection every model uses; falls back to the $redis global older apps set up
    def redis
      @redis || $redis || raise(Error, "no Redis connection: set RedisOrm.redis = Redis.new(...)")
    end

    # shared by every model that calls *use_uuid_as_id*
    def uuid_generator
      @uuid_generator ||= UUID.new
    end

    # warnings about data that couldn't be read back properly; set it to Rails.logger in a Rails app
    def logger
      @logger ||= Logger.new($stderr, level: Logger::WARN, progname: "redis_orm")
    end
  end

  # there is no Boolean class in Ruby so defining a special class to specify TrueClass or FalseClass objects
  class Boolean; end

  # base class of every error raised by RedisOrm
  class Error < StandardError
  end

  # it's raised when found request was initiated on the property/properties which have no index on it
  class NotIndexFound < Error
  end

  class RecordNotFound < Error
  end

  class TypeMismatchError < Error
  end

  class ArgumentsMismatch < Error
  end

  # raised by #save! and .create! when validations fail
  class RecordInvalid < Error
    attr_reader :record

    def initialize(record)
      @record = record
      super("Validation failed: #{record.errors.full_messages.join(', ')}")
    end
  end

  # raised by #save! and .create! when a before_* callback throws :abort
  class RecordNotSaved < Error
    attr_reader :record

    def initialize(message, record = nil)
      @record = record
      super(message)
    end
  end

  # raised by #destroy! when a before_destroy callback throws :abort
  class RecordNotDestroyed < Error
    attr_reader :record

    def initialize(message, record = nil)
      @record = record
      super(message)
    end
  end

  class Index
    attr_accessor :name, :options

    def initialize(name, options)
      @name = name
      @options = options
    end
  end

  class Base
    # included here, not in *inherited*: there they would land on Base only after the first model
    # was already defined, and models would share Base's validators
    include ActiveModel::Model
    include ActiveModel::Validations
    include ActiveModel::Dirty
    include ActiveModel::Conversion

    # before_/after_/around_ save, create, update and destroy; a before callback halts with *throw :abort*
    extend ActiveModel::Callbacks
    define_model_callbacks :save, :create, :update, :destroy

    include Utils
    include Associations::HasManyHelper
    extend Associations::BelongsTo
    extend Associations::HasMany
    extend Associations::HasOne

    class << self
      # Each model keeps its own definitions (a subclass of a model starts empty, as before).
      # RedisOrm::Base.descendants comes from ActiveSupport.

      # [{name: :title, class: "String", options: {...}}, ...]
      def properties
        @properties ||= []
      end

      # Index objects; compound indices are available too
      def indices
        @indices ||= []
      end

      # [{type: :belongs_to, foreign_model: :user, options: {...}}, ...]
      def associations
        @associations ||= []
      end

      # {seconds: 600, options: {if: proc}} once *expire* was called
      def expire_settings
        @expire_settings ||= {}
      end

      def uses_uuid_as_id?
        @use_uuid_as_id == true
      end

      # the first part of every key of this model ("user" in "user:1"); defaults to the model name
      def key_prefix
        @key_prefix ||= Keys.claim(model_name.singular, self)
      end

      # for a model whose default prefix is taken (Admin::User and AdminUser are both "admin_user")
      # or whose records should live under other keys; existing records stay under the old ones
      def key_prefix=(prefix)
        @key_prefix = Keys.claim(prefix.to_s, self)
      end

      # the model class for an association name like :article or :brochure, even inside a module
      def model_for(name)
        class_name = name.to_s.camelize
        models = RedisOrm::Base.descendants
        models.detect { |model| model.name == class_name } ||
          models.detect { |model| model.name.to_s.split('::').last == class_name }
      end

      # *options* currently supports
      #   *unique* Boolean
      #   *case_insensitive* Boolean
      def index(name, options = {})
        indices << Index.new(name, options)
      end

      def property(property_name, class_name, options = {})
        key_prefix # claims the prefix now, so that a clash with another model shows up when the app loads

        properties << {
          name: property_name, class: class_name.to_s, options: options
        }

        attr_accessor property_name

        define_method "#{property_name}=".to_sym do |val|
          # stored as JSON, so keys come back as strings: use them from the start, so that a record looks
          # the same before and after reloading (this also copies the hash, so records don't share a :default)
          val = val.deep_stringify_keys if class_name.to_s == 'Hash' && val.is_a?(Hash)

          public_send("#{property_name}_will_change!") unless val == instance_variable_get(:"@#{property_name}")
          instance_variable_set(:"@#{property_name}", val)
        end

        define_attribute_methods property_name # for ActiveModel::Dirty
      end

      def timestamps
        if !instance_methods.include?(:created_at) && !instance_methods.include?(:"created_at=")
          property :created_at, DateTime, default: ->{ Time.now }
        end
        
        if !instance_methods.include?(:modified_at) && !instance_methods.include?(:"modified_at=")
          property :modified_at, DateTime, default: ->{ Time.now }
        end
      end
      
      def expire(seconds, options = {})
        @expire_settings = {seconds: seconds, options: options}
      end

      def use_uuid_as_id
        @use_uuid_as_id = true
      end
      
      def count
        RedisOrm.redis.zcard(Keys.ids(key_prefix)).to_i
      end

      def first(options = {})
        find(:first, options)
      end

      def last(options = {})
        find(:last, options)
      end
      
      def find_indices(properties, options = {})
        properties.map!{|p| p.to_sym}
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
      
      # TODO refactor this messy function
      def all(options = {})
        limit = if options[:limit] && options[:offset]
          [options[:offset].to_i, options[:limit].to_i]
        elsif options[:limit]
          [0, options[:limit].to_i]
        else
          [0, -1]
        end
        
        order_max_limit = Time.now.to_f
        ids_key = Keys.ids(key_prefix)
        index = nil

        prepared_index = if !options[:conditions].blank? && options[:conditions].is_a?(Hash)
          condition_keys = options[:conditions].keys
          
          # if some condition includes object => get only the id of this object
          conds = options[:conditions].inject({}) do |sum, item|
            key, value = item
            if value.respond_to?(:model_name)
              sum.merge!({key => value.id})
            else
              sum.merge!({key => value})
            end
          end

          index = find_indices(condition_keys, {first: true})
          
          raise NotIndexFound if !index

          construct_prepared_index(index, conds)
        else
          if options[:order] && options[:order].is_a?(Array)
            key_prefix
          else
            ids_key
          end
        end

        order_by_property_is_string = false
        
        # if not array => created_at native order (in which ids were pushed to "#{model_name}:ids" set by default)
        direction = if !options[:order].blank?
          property = {}
          dir = if options[:order].is_a?(Array)
            property = properties.detect{|prop| prop[:name].to_s == options[:order].first.to_s}
            # for String values max limit for search key could be 1.0, but for Numeric values there's actually no limit
            order_max_limit = 100_000_000_000
            ids_key = Keys.sortable(prepared_index, options[:order].first)
            options[:order].size == 2 ? options[:order].last : 'asc'
          else
            property = properties.detect{|prop| prop[:name].to_s == options[:order].to_s}
            ids_key = prepared_index
            options[:order]
          end
          if property && property[:class].eql?("String") && property[:options][:sortable]
            order_by_property_is_string = true
          end
          dir
        else
          ids_key = prepared_index
          'asc'
        end

        if order_by_property_is_string
          if direction.to_s == 'desc'
            ids_length = RedisOrm.redis.llen(ids_key)
            limit = if options[:offset] && options[:limit]
              [(ids_length - options[:offset].to_i - options[:limit].to_i), (ids_length - options[:offset].to_i - 1)]
            elsif options[:limit]
              [ids_length - options[:limit].to_i, ids_length]
            elsif options[:offset]
              [0, (ids_length - options[:offset].to_i - 1)]
            else
              [0, -1]
            end
            RedisOrm.redis.lrange(ids_key, *limit).reverse.compact.collect{|id| find(id.split(':').last)}
          else
            limit = if options[:offset] && options[:limit]
              [options[:offset].to_i, (options[:offset].to_i + options[:limit].to_i)]
            elsif options[:limit]
              [0, options[:limit].to_i - 1]
            elsif options[:offset]
              [options[:offset].to_i, -1]
            else
              [0, -1]
            end
            RedisOrm.redis.lrange(ids_key, *limit).compact.collect{|id| find(id.split(':').last)}
          end
        else
          if index && index.options[:unique]
            id = RedisOrm.redis.get prepared_index
            model_name.to_s.camelize.constantize.find(id)
          else
            if direction.to_s == 'desc'
              ids = RedisOrm.redis.zrevrangebyscore(ids_key, order_max_limit, 0, limit: limit).compact
              ids.collect{|id| find(id)}
            else
              RedisOrm.redis.zrangebyscore(ids_key, 0, order_max_limit, limit: limit).compact.collect{|id| find(id)}
            end
          end
        end
      end

      def find(*args)
        if args.first.is_a?(Array)
          return [] if args.first.empty?
          args.first.map do |id|
            record = RedisOrm.redis.hgetall Keys.record(key_prefix, id)
            if record && !record.empty?
              new(record, id, true)
            end
          end.compact
        else
          return nil if args.empty? || args.first.nil?
          case first = args.shift
            when :all
              options = args.last
              options = {} if !options.is_a?(Hash)
              all(options)
            when :first
              options = args.last
              options = {} if !options.is_a?(Hash)
              all(options.merge({limit: 1}))[0]
            when :last
              options = args.last
              options = {} if !options.is_a?(Hash)
              reversed = options[:order] == 'desc' ? 'asc' : 'desc'
              all(options.merge({ limit: 1, order: reversed }))[0]
            else
              id = first
              record = RedisOrm.redis.hgetall Keys.record(key_prefix, id)
              record && record.empty? ? nil : new(record, id, true)
          end
        end        
      end

      def find!(*args)
        result = find(*args)
        if result.nil?
          raise RecordNotFound
        else
          result
        end
      end

      # callbacks (save, create, ...) run inside *save*, on the instance;
      # returns the record, unsaved if it was invalid or a callback halted
      def create(options = {})
        _create(options, &:save)
      end

      # like *create*, but raises RecordInvalid or RecordNotSaved instead of returning an unsaved record
      def create!(options = {})
        _create(options, &:save!)
      end

      private def _create(options)
        expire_in = options[:expire_in] || options["expire_in"]
        obj = new(options.except(:expire_in, "expire_in"), nil, false)
        return obj unless yield(obj)

        # make possible binding related models while creating class instance
        options.each do |k, v|
          if associations.detect{|h| h[:foreign_model] == k.to_sym || h[:options][:as] == k.to_sym}
            obj.send("#{k}=", v)
          end
        end

        RedisOrm.redis.expire(obj.__redis_record_key, expire_in.to_i) if !expire_in.blank?

        obj
      end
      
      DYNAMIC_FINDER = /\Afind_(all_)?by_(\w+)\z/

      # dynamic finders: find_by_first_name("Robert"), find_all_by_first_name_and_last_name("Robert", "Plant")
      def method_missing(method_name, *args, &block)
        match = DYNAMIC_FINDER.match(method_name.to_s)
        return super unless match

        find_all = !match[1].nil?
        properties = match[2].split('_and_')
        raise ArgumentsMismatch if properties.size != args.size
        properties_hash = properties.map(&:to_sym).zip(args).to_h

        index = find_indices(properties, :first => true)
        raise NotIndexFound if !index

        prepared_index = construct_prepared_index(index, properties_hash)

        if !find_all
          id = if index.options[:unique]
            RedisOrm.redis.get prepared_index
          else
            RedisOrm.redis.zrangebyscore(prepared_index, 0, Time.now.to_f, :limit => [0, 1])[0]
          end
          model_name.to_s.camelize.constantize.find(id)
        elsif index.options[:unique]
          [model_name.to_s.camelize.constantize.find(RedisOrm.redis.get(prepared_index))]
        else
          ids = RedisOrm.redis.zrangebyscore(prepared_index, 0, Time.now.to_f)
          model_name.to_s.camelize.constantize.find(ids)
        end
      end

      def respond_to_missing?(method_name, include_private = false)
        DYNAMIC_FINDER.match?(method_name.to_s) || super
      end
    end

    # could be invoked from has_many module (<< method)
    def to_a
      [self]
    end

    def __redis_record_key
      Keys.record(self.class.key_prefix, id)
    end
   
    def set_expire_on_reference_key(key)
      class_expire = self.class.expire_settings

      # if class method *expire* was invoked and number of seconds was specified then set expiry date on the HSET record key
      if class_expire[:seconds]
        set_expire = true

        if class_expire[:options][:if] && class_expire[:options][:if].class == Proc
          # *self* here refers to the instance of class which has_one association
          set_expire = class_expire[:options][:if][self]  # invoking specified *:if* Proc with current record as *self* 
        end

        RedisOrm.redis.expire(key, class_expire[:seconds].to_i) if set_expire
      end
    end
   
    # is called from RedisOrm::Associations::HasMany to save backlinks to saved records
    def get_associations
      self.class.associations
    end

    # is called from RedisOrm::Associations::HasMany to correctly save indices for associated records
    def get_indices
      self.class.indices
    end
    
    # a value read from redis as the property's type; +name+ (the property) is only used to say
    # which value couldn't be read
    def cast_to(type:, value:, name: nil)
      Types.deserialize(type, value, context: "#{model_name.name}##{name}")
    end

    def initialize(attributes = {}, id = nil, was_persisted = false)
      aligned_attributes = attributes.dup
      clear_changes_information

      if was_persisted # then we need to normalize values from Strings
        attributes.map do |attribute, value|
          property = self.class.properties.find { |prop| prop[:name].to_s == attribute.to_s }

          prop_value = if property && property[:class].to_s != value.class.to_s
            cast_to(type: property[:class], value: value, name: attribute)
          else
            value
          end
          aligned_attributes[attribute] = prop_value
        end
      end

      if ! was_persisted
        self.class.properties.each do |prop|
          calculated_value = if aligned_attributes[prop[:name]].nil? && !prop[:options][:default].nil?
            if prop[:options][:default].is_a?(Proc)
              prop[:options][:default].call
            else
              prop[:options][:default]
            end
          elsif aligned_attributes[prop[:name]].nil?
            cast_to(type: prop[:class], value: attributes[prop[:name]])
          else
            attributes[prop[:name]]
          end

          aligned_attributes[prop[:name]] = calculated_value
        end
      end

      super(aligned_attributes)

      # values just read from redis are not changes (otherwise every attribute would look changed from nil,
      # and the indices built from the "previous" values could not be found on update)
      clear_changes_information if was_persisted

      @persisted = was_persisted

      ## if this model uses uuid then id is a string otherwise it should be casted to Integer class
      # (new records keep a nil id: nil.to_i would turn it into 0)
      @id = self.class.uses_uuid_as_id? ? id : id.to_i unless id.nil?

      self
    end

    def id
      @id
    end

    alias :to_key :id
    
    def to_s
      inspected = "<#{model_name.name} id: #{@id}, "
      inspected += self.class.properties.inject([]) do |sum, prop|
        property_value = instance_variable_get(:"@#{prop[:name]}")
        property_value = '"' + property_value.to_s + '"' if prop[:class].eql?("String")
        property_value = 'nil' if property_value.nil?
        sum << "#{prop[:name]}: " + property_value.to_s
      end.join(', ')
      inspected += ">"
      inspected
    end
    
    def ==(other)
      return false if other.class != self.class

      same = true
      self.class.properties.each do |prop|
        other_val = other.public_send(prop[:name])
        self_val = public_send(prop[:name])
        # The issue occurs because ruby Time makes comparison with fractions of seconds. 
        # > t1.to_f
        # => 1395955158.547284
        # > t2.to_f
        # => 1395955158.547298
        if ['Time', 'DateTime'].include?(prop[:class].to_s)
          same = false if other_val.to_i != self_val.to_i
        else
          same = false if other_val != self_val
        end
      end
      same = false if self.id != other.id
      same
    end
    
    def persisted?
      @persisted
    end

    def get_next_id
      if self.class.uses_uuid_as_id?
        RedisOrm.uuid_generator.generate(:compact)
      else
        RedisOrm.redis.incr(Keys.id_counter(self.class.key_prefix))
      end
    end

    # returns self, or false if the record is invalid or a before_* callback threw :abort
    def save
      return false if !self.valid?

      saved = false

      # thrown when a before_create/before_update callback halts, so that after_save doesn't run either
      catch(:_redis_orm_halted) do
        run_callbacks :save do
          _check_mismatched_types_for_values

          completed = persisted? ? run_callbacks(:update) { _update_record } : run_callbacks(:create) { _create_record }
          throw :_redis_orm_halted unless completed

          changes_applied # for ActiveModel::Dirty
          saved = true
        end
      end

      saved ? self : false
    end

    # like *save*, but raises RecordInvalid (validation failed) or RecordNotSaved (a callback halted)
    def save!
      return self if save
      raise RecordInvalid.new(self) if errors.any?
      raise RecordNotSaved.new("Failed to save the record: a before_* callback threw :abort", self)
    end

    def find_position_to_insert(sortable_key, value)
      end_index = RedisOrm.redis.llen(sortable_key)

      return 0 if end_index == 0
      
      start_index = 0
      pivot_index = end_index / 2

      start_el = RedisOrm.redis.lindex(sortable_key, start_index)
      end_el   = RedisOrm.redis.lindex(sortable_key, end_index - 1)
      pivot_el = RedisOrm.redis.lindex(sortable_key, pivot_index)

      while start_index != end_index
        # aa..ab..ac..bd <- ad
        if start_el.split(':').first > value # Michael > Abe
          return 0
        elsif end_el.split(':').first < value # Abe < Todd 
          return end_el
        elsif start_el.split(':').first == value # Abe == Abe
          return start_el
        elsif pivot_el.split(':').first == value # Todd == Todd
          return pivot_el
        elsif end_el.split(':').first == value
          return end_el
        elsif (start_el.split(':').first < value) && (pivot_el.split(':').first > value)
          start_index = start_index
          prev_pivot_index = pivot_index
          pivot_index = start_index + ((end_index - pivot_index) / 2)
          end_index   = prev_pivot_index
        elsif (pivot_el.split(':').first < value) && (end_el.split(':').first > value) # M < V && Y > V
          start_index = pivot_index
          pivot_index = pivot_index + ((end_index - pivot_index) / 2)
          end_index   = end_index          
        end
        start_el = RedisOrm.redis.lindex(sortable_key, start_index)
        end_el   = RedisOrm.redis.lindex(sortable_key, end_index - 1)
        pivot_el = RedisOrm.redis.lindex(sortable_key, pivot_index)
      end
      start_el
    end
    
    def update_attributes(attributes)
      if attributes.is_a?(Hash)
        attributes.each do |key, value|
          self.send("#{key}=".to_sym, value) if self.respond_to?("#{key}=".to_sym)
        end
      end
      save
    end

    def update_attribute(attribute_name, attribute_value)
      self.send("#{attribute_name}=".to_sym, attribute_value) if self.respond_to?("#{attribute_name}=".to_sym)
      save
    end

    # returns true, or false if a before_destroy callback threw :abort
    def destroy
      run_callbacks :destroy do
        # reference indices are keyed by the associated record, so resolve them before the links are deleted below
        reference_index_keys = get_indices.select { |index| index.options[:reference] }.filter_map do |index|
          associated = public_send(index.name)
          [index, _reference_index_key(index, associated)] if associated
        end

        _remove_sortable_entries

        self.class.properties.each do |prop|
          RedisOrm.redis.hdel(__redis_record_key, prop[:name].to_s)
        end

        RedisOrm.redis.zrem Keys.ids(self.class.key_prefix), @id

        # also we need to delete *indices* of associated records
        _associated_index_prefixes.each do |prefix|
          _value_indices.each { |index| _remove_from_index(_index_key(index, prefix), index) }
        end
      
        # also we need to delete *links* to associated records
        if !self.class.associations.empty?
          self.class.associations.each do |assoc|

            records = []

            case assoc[:type]
              when :belongs_to
                foreign_model_name = assoc[:options][:as] ? assoc[:options][:as] : assoc[:foreign_model]
                if assoc[:options][:polymorphic]
                  records << self.send(foreign_model_name)
                  RedisOrm.redis.del(Keys.polymorphic_type(self.class.key_prefix, @id, foreign_model_name))
                  RedisOrm.redis.del(Keys.polymorphic_id(self.class.key_prefix, @id, foreign_model_name))
                else
                  records << self.send(foreign_model_name)
                  # under the :as name, like the setter stores it
                  RedisOrm.redis.del Keys.association(self.class.key_prefix, @id, foreign_model_name)
                end
              when :has_one
                foreign_model_name = assoc[:options][:as] ? assoc[:options][:as] : assoc[:foreign_model]
                records << self.send(foreign_model_name)

                RedisOrm.redis.del Keys.association(self.class.key_prefix, @id, foreign_model_name)
              when :has_many
                foreign_models_name = assoc[:options][:as] ? assoc[:options][:as] : assoc[:foreign_models]
                records += self.send(foreign_models_name)

                # delete all members             
                RedisOrm.redis.del Keys.association(self.class.key_prefix, @id, foreign_models_name)
            end

            # check whether foreign_model also has an assoc to the destroying record
            # and remove an id of destroing record from each of associated sets
            if !records.compact.empty?
              records.compact.each do |record|
                # we make 3 different checks rather then 1 with elsif to ensure that all associations will be processed
                # it's covered in test/option_test in "should delete link to associated record when record was deleted" scenario
                # for if class Album; has_one :photo, :as => :front_photo; has_many :photos; end
                # end some photo from the album will be deleted w/o these checks only first has_one will be triggered
                record_associations = record.get_associations
                record_key_prefix = record.class.key_prefix

                if record_associations.detect{|h| h[:type] == :belongs_to && h[:foreign_model] == model_name.singular.to_sym}
                  RedisOrm.redis.del Keys.association(record_key_prefix, record.id, model_name.singular)
                end

                if record_associations.detect{|h| h[:type] == :has_one && h[:foreign_model] == model_name.singular.to_sym}
                  RedisOrm.redis.del Keys.association(record_key_prefix, record.id, model_name.singular)
                end

                if record_associations.detect{|h| h[:type] == :has_many && h[:foreign_models] == model_name.plural.to_sym}
                  RedisOrm.redis.zrem Keys.association(record_key_prefix, record.id, model_name.plural), @id
                end
              end
            end

            if assoc[:options][:dependent] == :destroy
              if !records.compact.empty?
                records.compact.each do |r|
                  r.destroy
                end
              end
            end
          end
        end

        # remove this record (and only this record) from its indices
        _value_indices.each do |index|
          _remove_from_index(_construct_prepared_index(index), index) # instance method not class one!
        end
        reference_index_keys.each { |index, key| _remove_from_index(key, index) }

        true # if there were no errors just return true, so *if* conditions would work
      end
    end

    # like *destroy*, but raises RecordNotDestroyed when a before_destroy callback halts
    def destroy!
      destroy || raise(RecordNotDestroyed.new("Failed to destroy the record: before_destroy threw :abort", self))
    end

    # -- called by HasManyProxy (public only because the proxy is another object) --

    # +record+ was just added to this record's has_many +via+: make +record+ point back here
    # (category.articles for article.categories, comment.user for user.comments).
    # Going through +record+'s own association keeps its other links right, e.g. a comment
    # that is moved to another user leaves the old user's list. An association is never
    # its own inverse, so self-referential ones (user.friends) stay one-way.
    def _add_backlink(record, via)
      if (name = _inverse_has_many_name(record, except: via))
        key = Keys.association(record.class.key_prefix, record.id, name)
        record.public_send(name) << self unless RedisOrm.redis.zrank(key, @id)
      elsif (name = _inverse_singular_name(record, [:belongs_to, :has_one]))
        record.public_send("#{name}=", self) unless _same_record?(record.public_send(name), self)
      end
    end

    # +record+ was just removed from this record's has_many +via+: drop its link back here
    def _remove_backlink(record, via)
      if (name = _inverse_has_many_name(record, except: via))
        record.public_send(name).remove(self)
      elsif (name = _inverse_singular_name(record, [:belongs_to, :has_one]))
        record.public_send("#{name}=", nil) if _same_record?(record.public_send(name), self)
      end
    end

    # removes this record from the value indices kept under +scope+ (e.g. "user:1:comments")
    def _remove_index_entries(scope)
      _value_indices.each { |index| _remove_from_index(_index_key(index, scope), index) }
    end

  protected
    # runs inside the create callbacks: like in ActiveRecord, the id is assigned after before_create
    def _create_record
      @id = get_next_id
      RedisOrm.redis.zadd Keys.ids(self.class.key_prefix), Time.now.to_f, @id
      @persisted = true

      self.created_at = Time.now if respond_to?(:created_at) && self.created_at.nil?
      self.modified_at = Time.now if respond_to?(:modified_at)

      _save_to_redis # main work done here
      _save_new_indices
      true
    end

    # runs inside the update callbacks, so changes made by before_update are stored and indexed too
    def _update_record
      self.modified_at = Time.now if respond_to?(:modified_at)

      _check_indices_for_persisted # remove old indices if needed
      _save_to_redis
      _save_new_indices
      true
    end

    # this record's key for +index+ within +scope+ ("user" or "user:1:comments");
    # +overrides+ replaces current values (e.g. with previous ones)
    def _index_key(index, scope, overrides = {})
      pairs = Array(index.name).map do |part|
        [part, overrides.fetch(part) { instance_variable_get(:"@#{part}") }]
      end
      Keys.index(scope, pairs, case_insensitive: index.options[:case_insensitive])
    end

    def _construct_prepared_index(index, overrides = {})
      _index_key(index, self.class.key_prefix, overrides)
    end

    # "note:owner:1" holds ids of notes whose owner is user 1
    def _reference_index_key(index, associated_record)
      Keys.reference_index(self.class.key_prefix, index.name, associated_record.id,
                           case_insensitive: index.options[:case_insensitive])
    end

    # adds this record's id to an index key: the only id for a unique index, one of many otherwise
    def _add_to_index(key, index)
      if index.options[:unique]
        RedisOrm.redis.set(key, @id)
      else
        RedisOrm.redis.zadd(key, Time.now.to_f, @id)
      end
    end

    # keeps the reference index of association +name+ (if it has one, e.g. "note:owner:<user id>")
    # in step when the association changes from +old_record+ to +new_record+ (either may be nil)
    def _update_reference_index(name, old_record, new_record)
      get_indices.select { |index| index.options[:reference] && index.name == name }.each do |index|
        _remove_from_index(_reference_index_key(index, old_record), index) if old_record
        _add_to_index(_reference_index_key(index, new_record), index) if new_record
      end
    end

    # removes this record's id from an index key without touching other records stored there
    def _remove_from_index(key, index)
      if index.options[:unique]
        RedisOrm.redis.del(key) if RedisOrm.redis.get(key) == @id.to_s
      else
        RedisOrm.redis.zrem(key, @id)
      end
    end

    # indices on own properties (reference indices are keyed by associated records instead)
    def _value_indices
      self.class.indices.reject { |index| index.options[:reference] }
    end

    # scopes of the has_many index keys kept by records this one belongs to, e.g. "user:1:comments"
    def _associated_index_prefixes
      self.class.associations.filter_map do |assoc|
        next unless assoc[:type] == :belongs_to
        owner = public_send(assoc[:options][:as] || assoc[:foreign_model])
        Keys.association(owner.class.key_prefix, owner.id, model_name.plural) if owner
      end
    end

    def _sortable_keys(prop, overrides = {})
      [model_prop_ids(prop)] + self.class.indices.map do |index|
        Keys.sortable(_construct_prepared_index(index, overrides), prop[:name])
      end
    end

    # removes every sortable entry of this record, using +overrides+ (previous values) where given
    def _remove_sortable_entries(overrides = {})
      self.class.properties.select { |prop| prop[:options][:sortable] }.each do |prop|
        value = overrides.fetch(prop[:name]) { instance_variable_get(:"@#{prop[:name]}") }
        _sortable_keys(prop, overrides).each do |key|
          if prop[:class].eql?("String")
            RedisOrm.redis.lrem key, 0, Keys.sortable_member(value, @id)
          else
            RedisOrm.redis.zrem key, @id
          end
        end
      end
    end

    def _insert_sorted(key, value, member)
      position = find_position_to_insert(key, value)
      position == 0 ? RedisOrm.redis.lpush(key, member) : RedisOrm.redis.linsert(key, "AFTER", position, member)
    end

    # name of the has_many on +record+ that points back to this model, e.g. :comments (or :replies with :as).
    # +except+ is the association the link is made through: on the same model it isn't its own inverse
    def _inverse_has_many_name(record, except: nil)
      names = record.get_associations.filter_map do |h|
        next unless h[:type] == :has_many && h[:foreign_models] == model_name.plural.to_sym
        (h[:options][:as] || h[:foreign_models]).to_sym
      end
      names.delete(except.to_sym) if except && record.class == self.class
      names.first
    end

    # name of the belongs_to/has_one on +record+ that points back to this model
    def _inverse_singular_name(record, types)
      assoc = record.get_associations.detect do |h|
        types.include?(h[:type]) && h[:foreign_model] == model_name.singular.to_sym
      end
      assoc && (assoc[:options][:as] || assoc[:foreign_model]).to_sym
    end

    def _same_record?(a, b)
      !a.nil? && !b.nil? && a.model_name.singular == b.model_name.singular && a.id.to_s == b.id.to_s
    end

    # drops the link that +record+ keeps back to this one, when this one stops pointing to +record+
    def _unlink_from(record)
      if (name = _inverse_has_many_name(record))
        RedisOrm.redis.zrem(Keys.association(record.class.key_prefix, record.id, name), @id)
        _remove_index_entries(Keys.association(record.class.key_prefix, record.id, model_name.plural))
      elsif (name = _inverse_singular_name(record, [:belongs_to, :has_one]))
        # only if it still points to us; going through the setter also cleans its reference index
        if RedisOrm.redis.get(Keys.association(record.class.key_prefix, record.id, name)) == @id.to_s
          record.public_send("#{name}=", nil)
        end
      end
    end

    def _check_mismatched_types_for_values
      # an exception should be raised before all saving procedures if wrong value type is specified (especcially true for Arrays and Hashes)
      self.class.properties.each do |prop|
        prop_value = self.send(prop[:name].to_sym)
        if prop_value && prop[:class] != prop_value.class.to_s && ['Array', 'Hash'].include?(prop[:class].to_s)
          raise TypeMismatchError 
        end
      end
    end
    
    def _check_indices_for_persisted
      changed = self.class.properties.map { |prop| prop[:name] }.select { |name| public_send(:"#{name}_changed?") }
      previous = changed.to_h { |name| [name, public_send(:"#{name}_change").first] }

      # drop every sortable entry stored under the old values; _save_to_redis adds them back with current ones
      _remove_sortable_entries(previous)

      affected = _value_indices.select { |index| (Array(index.name) & changed).any? }
      return if affected.empty?

      # remove this record from index keys built from old values (other records sharing a value stay);
      # _save_new_indices adds the new ones
      affected.each { |index| _remove_from_index(_construct_prepared_index(index, previous), index) }

      # same for indices kept by records this one belongs to, e.g. "user:1:comments:moderated:false"
      _associated_index_prefixes.each do |prefix|
        affected.each do |index|
          _remove_from_index(_index_key(index, prefix, previous), index)
          save_index_for_associated_record(index, self, prefix)
        end
      end
    end

    # "sortable_user:name_ids"
    def model_prop_ids(prop)
      Keys.sortable(self.class.key_prefix, prop[:name])
    end

    def _save_to_redis
      self.class.properties.each do |prop|
        prop_value = self.send(prop[:name].to_sym)

        if prop_value.nil? && !prop[:options][:default].nil?
          prop_value = prop[:options][:default]
        end

        #TODO put out of loop
        RedisOrm.redis.hset(__redis_record_key, prop[:name].to_s, Types.serialize(prop[:class], prop_value))

        set_expire_on_reference_key(__redis_record_key)
        
        # if some property need to be sortable add id of the record to the appropriate sorted set
        # (the global one and one per index); old entries were removed before saving
        if prop[:options][:sortable]
          raw_value = instance_variable_get(:"@#{prop[:name]}")
          if prop[:class].eql?("String")
            member = Keys.sortable_member(raw_value, @id)
            # each list has its own neighbours, so the insert position is looked up per list
            _sortable_keys(prop).each { |key| _insert_sorted(key, raw_value.to_s, member) }
          else
            score = Types.score(prop[:class], raw_value)
            _sortable_keys(prop).each { |key| RedisOrm.redis.zadd key, score, @id }
          end
        end
      end
    end

    def _save_new_indices
      # save new indices (not *reference* onces (for example not these *belongs_to :note, :index => true*)) in order to sort by finders
      # city:name:Chicago => 1
      _value_indices.each do |index|
        _add_to_index(_construct_prepared_index(index), index)
      end
    end
  end
end
