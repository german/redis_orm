module RedisOrm
  # What a model declares: properties, indices, expiry, the kind of id, and the key prefix its records
  # are stored under. Associations are declared by Associations::BelongsTo, HasMany and HasOne.
  # Each model keeps its own definitions (a subclass of a model starts empty).
  module Definition
    extend ActiveSupport::Concern

    class_methods do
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

        define_method :"#{property_name}=" do |val|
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
    end
  end
end
