module RedisOrm
  # Writing records: create, save, update and destroy. The writes of one save or destroy, including
  # the ones it makes to other records, are sent together in one MULTI/EXEC (see WriteBatch).
  module Persistence
    extend ActiveSupport::Concern

    class_methods do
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
        # set in the save's own MULTI, so the record never exists without it
        obj.instance_variable_set(:@_expire_in, ttl_seconds(expire_in, "expire_in")) if !expire_in.blank?
        saved = begin
          yield(obj)
        ensure
          obj.remove_instance_variable(:@_expire_in) if obj.instance_variable_defined?(:@_expire_in)
        end
        return obj unless saved

        # make possible binding related models while creating class instance
        options.each do |k, v|
          if associations.detect{|h| h[:foreign_model] == k.to_sym || h[:options][:as] == k.to_sym}
            obj.send("#{k}=", v)
          end
        end

        obj
      end
    end

    def get_next_id
      if self.class.uses_uuid_as_id?
        SecureRandom.uuid.delete("-") # random (v4), in the 32 hex characters format ids always had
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

    def update_attributes(attributes)
      if attributes.is_a?(Hash)
        attributes.each do |key, value|
          self.send(:"#{key}=", value) if self.respond_to?(:"#{key}=")
        end
      end
      save
    end

    def update_attribute(attribute_name, attribute_value)
      self.send(:"#{attribute_name}=", attribute_value) if self.respond_to?(:"#{attribute_name}=")
      save
    end

    # Adds +by+ to an Integer or Float property in redis (HINCRBY / HINCRBYFLOAT), so increments made at
    # the same time by other threads or processes all count; the property then holds the sum redis returned.
    # Like ActiveRecord's increment!, it skips validations and callbacks.
    #
    # Not for indexed or sortable properties: moving the record between their keys needs the old value,
    # which another increment could change meanwhile.
    def increment!(attribute, by = 1)
      raise RecordNotSaved.new("Failed to increment #{attribute}: the record isn't saved yet", self) unless persisted?

      name = attribute.to_s
      prop = self.class.properties.detect { |property| property[:name].to_s == name }
      raise Error, "#{model_name.name} has no property #{name}" unless prop
      raise Error, "#{model_name.name}##{name} isn't an Integer or Float" unless %w[Integer Float].include?(prop[:class])
      raise Error, "#{model_name.name}##{name} is sortable, so it can't be incremented atomically" if prop[:options][:sortable]
      if self.class.indices.any? { |index| Array(index.name).map(&:to_s).include?(name) }
        raise Error, "#{model_name.name}##{name} has an index, so it can't be incremented atomically"
      end

      value = if prop[:class] == "Float"
        RedisOrm.redis.hincrbyfloat(__redis_record_key, name, by.to_f)
      else
        RedisOrm.redis.hincrby(__redis_record_key, name, by.to_i)
      end

      instance_variable_set(:"@#{name}", value)
      clear_attribute_changes([name]) # it's what redis holds, not an unsaved change
      self
    end

    # increment!(attribute, -by)
    def decrement!(attribute, by = 1)
      increment!(attribute, -by)
    end

    # returns true, or false if a before_destroy callback threw :abort
    def destroy
      run_callbacks :destroy do
        # deletes are collected and sent in one MULTI/EXEC at the end, with the unlinking of other
        # records and dependent destroys (reads still see the record)
        _batch_writes { _destroy_record }
      end
    end

    # like *destroy*, but raises RecordNotDestroyed when a before_destroy callback halts
    def destroy!
      destroy || raise(RecordNotDestroyed.new("Failed to destroy the record: before_destroy threw :abort", self))
    end

    protected

    # runs inside the create callbacks: like in ActiveRecord, the id is assigned after before_create
    def _create_record
      @id = get_next_id # INCR needs its reply, so it's sent before the batch
      @persisted = true

      self.created_at = Time.now if respond_to?(:created_at) && self.created_at.nil?
      self.modified_at = Time.now if respond_to?(:modified_at)

      # if preparing the writes fails nothing is sent, so the record is still new
      # (once the batch is sent, redis has the record even if one of its commands failed)
      still_new = -> { @id = nil; @persisted = false }
      _batch_writes(on_abort: still_new) do
        _redis_writes.zadd Keys.ids(self.class.key_prefix), Time.now.to_f, @id
        _save_to_redis # main work done here
        _save_new_indices
      end
      true
    end

    # runs inside the update callbacks, so changes made by before_update are stored and indexed too
    def _update_record
      self.modified_at = Time.now if respond_to?(:modified_at)

      _batch_writes do
        _check_indices_for_persisted # remove old indices if needed
        _save_to_redis
        _save_new_indices
      end
      true
    end

    # runs inside the destroy callbacks and a write batch
    def _destroy_record
      # reference indices are keyed by the associated record, so find them before the links go
      reference_index_keys = _reference_index_keys

      _remove_sortable_entries
      _redis_writes.del(__redis_record_key)
      _redis_writes.zrem(Keys.ids(self.class.key_prefix), @id)

      # this record's entries in indices kept by the records it belongs to ("user:1:comments:moderated:false")
      _associated_index_prefixes.each { |scope| _remove_index_entries(scope) }

      self.class.associations.each { |assoc| _destroy_links(assoc) }

      # this record's own index entries
      _value_indices.each { |index| _remove_from_index(_construct_prepared_index(index), index) }
      reference_index_keys.each { |index, key| _remove_from_index(key, index) }

      true # if there were no errors just return true, so *if* conditions would work
    end

    # deletes this record's keys of association +assoc+, drops the links the associated records keep
    # back to this one, and destroys those records if the association is *dependent: :destroy*
    def _destroy_links(assoc)
      name = (assoc[:options][:as] || assoc[:foreign_models] || assoc[:foreign_model]).to_sym
      records = public_send(name).to_a.compact # has_many: the records; belongs_to/has_one: [record] or []

      prefix = self.class.key_prefix
      if assoc[:options][:polymorphic]
        _redis_writes.del(Keys.polymorphic_type(prefix, @id, name), Keys.polymorphic_id(prefix, @id, name))
      else
        # under the :as name, like the setter stores it
        _redis_writes.del(Keys.association(prefix, @id, name))
      end

      records.each { |record| _unlink_destroyed_from(record) }
      records.each(&:destroy) if assoc[:options][:dependent] == :destroy
    end

    # writes made inside the block are sent together in one MULTI/EXEC, see WriteBatch.run
    def _batch_writes(on_abort: nil, &block)
      WriteBatch.run(on_abort: on_abort, &block)
    end

    # where writes go: the batch of the operation in progress, or straight to redis
    def _redis_writes
      WriteBatch.writer
    end

    def _save_to_redis
      fields = self.class.properties.to_h do |prop|
        prop_value = self.send(prop[:name].to_sym)
        prop_value = prop[:options][:default] if prop_value.nil? && !prop[:options][:default].nil?
        [prop[:name].to_s, Types.serialize(prop[:class], prop_value)]
      end

      # all properties in one HSET (it used to be one HSET, and one EXPIRE, per property)
      _redis_writes.hset(__redis_record_key, fields) unless fields.empty?
      set_expire_on_reference_key(__redis_record_key)
      _redis_writes.expire(__redis_record_key, @_expire_in) if @_expire_in # create(..., expire_in:)

      _add_sortable_entries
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
  end
end
