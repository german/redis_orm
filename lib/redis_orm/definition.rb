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

      # The model class for an association name like :article or :brochure, even inside a module, or
      # for a stored singular name like "epsilon_board" (Epsilon::Board). +context+ is the model that
      # declares the association: a model in its own module wins (Epsilon::Task's :board is Epsilon::Board).
      def model_for(name, context = nil)
        class_name = name.to_s.camelize
        namespace = context&.name.to_s.deconstantize
        models = RedisOrm::Base.descendants.select(&:name) # (a class without a name yet has no model name)

        (namespace.present? && models.detect { |model| model.name == "#{namespace}::#{class_name}" }) ||
          models.detect { |model| model.name == class_name } ||
          models.detect { |model| model.model_name.singular == name.to_s } ||
          models.detect { |model| model.name.split('::').last == class_name }
      end

      # the name an association is used under: its :as name, or :user for belongs_to :user
      def association_name(assoc)
        (assoc[:options][:as] || assoc[:foreign_models] || assoc[:foreign_model]).to_sym
      end

      # the model an association points to (nil for a polymorphic belongs_to, which can point to any)
      def association_target(assoc)
        return if assoc[:options][:polymorphic]

        name = assoc[:type] == :has_many ? assoc[:foreign_models].to_s.singularize : assoc[:foreign_model]
        model_for(name, self)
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

      # TTL of every record (and its association keys): *expire 15.minutes*, or in seconds.
      # A time (*expire 15.minutes.from_now*) is evaluated once, when the class loads, so it's read
      # as the time left then; prefer the duration.
      def expire(ttl, options = {})
        seconds = ttl_seconds(ttl, "expire")
        if ttl_time?(ttl)
          RedisOrm.logger.warn("#{name}: expire with a time (e.g. 15.minutes.from_now) is read as the time " \
                               "left when the class is loaded; give the duration instead, e.g. expire 15.minutes")
        end
        @expire_settings = {seconds: seconds, options: options}
      end

      def use_uuid_as_id
        @use_uuid_as_id = true
      end

      private

      # seconds to live given a duration (15.minutes), seconds (Integer or numeric String),
      # or the time to expire at (15.minutes.from_now, a Date); raises ArgumentError unless positive
      def ttl_seconds(ttl, option)
        seconds = ttl_time?(ttl) ? (ttl.to_time - Time.now).ceil : ttl.to_i
        raise ArgumentError, "#{option} must be a positive duration or a future time, got #{ttl.inspect}" unless seconds.positive?

        seconds
      end

      # (a TimeWithZone counts as a Time)
      def ttl_time?(ttl)
        ttl.is_a?(Time) || ttl.is_a?(Date) # DateTime is a Date
      end
    end
  end
end
