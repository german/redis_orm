module RedisOrm
  # Keeping a record's index entries and sortable sets in step with its values:
  #
  # * value indices: "user:name:Bob" (or "user:1:comments:moderated:true" within an association)
  #   holds the ids of records with that value; a unique index holds the one id
  # * reference indices (*belongs_to :owner, index: true*): "note:owner:1" holds ids of user 1's notes
  # * sortable properties: "user:age_ids" (and "user:name:Bob:age_ids" per index) scored by value
  module Indexing
    extend ActiveSupport::Concern

    class_methods do
      # Sortable String properties used to be kept in lists, and are sorted sets now: run this once
      # per model with sortable properties after upgrading. It deletes the old lists and adds every
      # record to the sorted sets again. It loads all records of the model.
      def rebuild_sortable_indices!
        sortable = properties.select { |prop| prop[:options][:sortable] }
        return if sortable.empty?

        records = all
        keys = records.flat_map { |record| sortable.flat_map { |prop| record.send(:_sortable_keys, prop) } }.uniq
        lists = keys.select { |key| RedisOrm.redis.type(key) == "list" }
        RedisOrm.redis.del(*lists) unless lists.empty?

        records.each { |record| record.send(:_batch_writes) { record.send(:_add_sortable_entries) } }
      end
    end

    # -- called by HasManyProxy (public only because the proxy is another object) --

    # adds this record to the value indices kept under +scope+ (e.g. "user:1:comments")
    def _add_index_entries(scope)
      _value_indices.each { |index| _add_to_index(_index_key(index, scope), index) }
    end

    # removes this record from the value indices kept under +scope+ (e.g. "user:1:comments")
    def _remove_index_entries(scope)
      _value_indices.each { |index| _remove_from_index(_index_key(index, scope), index) }
    end

    protected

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

    # [index, key] of each reference index this record is in now
    def _reference_index_keys
      get_indices.select { |index| index.options[:reference] }.filter_map do |index|
        associated = public_send(index.name)
        [index, _reference_index_key(index, associated)] if associated
      end
    end

    # adds this record's id to an index key: the only id for a unique index, one of many otherwise
    def _add_to_index(key, index)
      if index.options[:unique]
        _redis_writes.set(key, @id)
      else
        _redis_writes.zadd(key, Time.now.to_f, @id)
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
        _redis_writes.del(key) if RedisOrm.redis.get(key) == @id.to_s
      else
        _redis_writes.zrem(key, @id)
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

    def _save_new_indices
      # save new indices (not *reference* onces (for example not these *belongs_to :note, :index => true*)) in order to sort by finders
      # city:name:Chicago => 1
      _value_indices.each do |index|
        _add_to_index(_construct_prepared_index(index), index)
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
          _add_to_index(_index_key(index, prefix), index)
        end
      end
    end

    # "sortable_user:name_ids"
    def model_prop_ids(prop)
      Keys.sortable(self.class.key_prefix, prop[:name])
    end

    def _sortable_keys(prop, overrides = {})
      [model_prop_ids(prop)] + self.class.indices.map do |index|
        Keys.sortable(_construct_prepared_index(index, overrides), prop[:name])
      end
    end

    # adds this record to the sorted set of each sortable property (the global one and one per index);
    # on update the old entries were removed before saving
    def _add_sortable_entries
      self.class.properties.select { |prop| prop[:options][:sortable] }.each do |prop|
        raw_value = instance_variable_get(:"@#{prop[:name]}")
        if prop[:class].eql?("String")
          _sortable_keys(prop).each { |key| _redis_writes.zadd key, 0, Keys.sortable_member(raw_value, @id) }
        else
          score = Types.score(prop[:class], raw_value)
          _sortable_keys(prop).each { |key| _redis_writes.zadd key, score, @id }
        end
      end
    end

    # removes every sortable entry of this record, using +overrides+ (previous values) where given
    def _remove_sortable_entries(overrides = {})
      self.class.properties.select { |prop| prop[:options][:sortable] }.each do |prop|
        value = overrides.fetch(prop[:name]) { instance_variable_get(:"@#{prop[:name]}") }
        _sortable_keys(prop, overrides).each do |key|
          member = prop[:class].eql?("String") ? Keys.sortable_member(value, @id) : @id
          _redis_writes.zrem key, member
        end
      end
    end
  end
end
