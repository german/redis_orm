module RedisOrm
  # Every Redis key RedisOrm reads or writes is named here.
  # +prefix+ is a model's key_prefix ("user"); +scope+ is a prefix or an association scope ("user:1:comments").
  module Keys
    SEPARATOR = ":"

    @owners = {}
    @owners_lock = Mutex.new

    module_function

    # "user:1": hash with the record's properties
    def record(prefix, id)
      join(prefix, id)
    end

    # "user:ids": sorted set of every id, scored by creation time
    def ids(prefix)
      join(prefix, "ids")
    end

    # "user:id": counter for the next integer id
    def id_counter(prefix)
      join(prefix, "id")
    end

    # "comment:1:user" (belongs_to/has_one: the associated id) or "user:1:comments" (has_many: sorted set of ids);
    # +name+ is the association's name, i.e. its :as option if given
    def association(prefix, id, name)
      join(prefix, id, name)
    end

    # "catalog_item:1:resource_type" and "catalog_item:1:resource_id" for a polymorphic belongs_to
    def polymorphic_type(prefix, id, name)
      join(prefix, id, "#{name}_type")
    end

    def polymorphic_id(prefix, id, name)
      join(prefix, id, "#{name}_id")
    end

    # "user:first_name:Robert:last_name:Plant": ids of records with these values;
    # +pairs+ are [[property, value], ...] in the index's order
    def index(scope, pairs, case_insensitive: false)
      key = join(scope, *pairs.flatten(1))
      case_insensitive ? key.downcase : key
    end

    # "note:owner:1": ids of notes whose owner is user 1
    def reference_index(prefix, association_name, associated_id, case_insensitive: false)
      index(prefix, [[association_name, associated_id]], case_insensitive: case_insensitive)
    end

    # "sortable_user:name_ids", or within an index "sortable_user:age:30:name_ids"
    def sortable(scope, property)
      "#{scope}#{SEPARATOR}#{property}_ids"
    end

    # "Abe\0002": a member of a sortable String property's sorted set. All members score 0, so redis
    # orders them by their bytes: by the value first, then by id. The NUL byte sorts below any
    # character, so "Abe" comes before "Abe Lincoln" and "Abe0" (":" would put it after "Abe0").
    def sortable_member(value, id)
      "#{value}#{SORTABLE_MEMBER_SEPARATOR}#{id}"
    end

    # the record id in a sortable member (the value itself may contain anything)
    def sortable_member_id(member)
      member.rpartition(SORTABLE_MEMBER_SEPARATOR).last
    end

    SORTABLE_MEMBER_SEPARATOR = "\0"

    def join(*parts)
      parts.join(SEPARATOR)
    end

    # Records +prefix+ as +model+'s; raises if another model already stores its records there.
    # A class defined again under the same name (code reloading) takes the prefix over.
    def claim(prefix, model)
      @owners_lock.synchronize do
        owner = @owners[prefix]
        if owner && !owner.equal?(model) && owner.name != model.name
          raise Error, "#{model.name} and #{owner.name} would both store their records under " \
                       "\"#{prefix}:\" keys; give one of them another prefix with self.key_prefix = \"...\""
        end
        @owners[prefix] = model
      end
      prefix
    end
  end
end
