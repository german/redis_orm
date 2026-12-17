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
require 'active_support/core_ext/string/conversions' # to_time
require 'active_support/core_ext/hash/keys' # deep_stringify_keys
require 'active_support/concern'

module RedisOrm
  # The base class of every model. Its parts live in their own modules:
  #
  # * Definition  - properties, indices, expiry, key prefix (class level)
  # * Finders     - find, all, count, dynamic finders (through Query)
  # * Persistence - create, save, update, destroy
  # * Indexing    - index entries and sortable sets
  # * Linking     - keeping both sides of an association in step
  # * Associations::BelongsTo, HasMany, HasOne - the association declarations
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

    include Definition
    include Finders
    include Persistence
    include Indexing
    include Linking
    extend Associations::BelongsTo
    extend Associations::HasMany
    extend Associations::HasOne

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
    end

    # (to_key comes from ActiveModel::Conversion: [id], or nil for a new record)
    def id
      @id
    end

    def persisted?
      @persisted
    end

    # could be invoked from has_many module (<< method)
    def to_a
      [self]
    end

    def to_s
      inspected = "<#{model_name.name} id: #{@id}, "
      inspected += self.class.properties.inject([]) do |sum, prop|
        property_value = instance_variable_get(:"@#{prop[:name]}")
        property_value = '"' + property_value.to_s + '"' if prop[:class].eql?("String")
        property_value = 'nil' if property_value.nil?
        sum << ("#{prop[:name]}: " + property_value.to_s)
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

        _redis_writes.expire(key, class_expire[:seconds].to_i) if set_expire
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
  end
end
