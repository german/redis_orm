module RedisOrm
  # Keeping both sides of an association in step: when this record links to another one (or stops),
  # the other record's association back to this model (its *inverse*) is updated too, e.g.
  # comment.user for user.comments, or category.articles for article.categories.
  module Linking
    # an association on another model that can point back to this model;
    # +type+ is :has_many, :belongs_to or :has_one, +name+ is its :as name where it has one
    Inverse = Struct.new(:type, :name, :polymorphic)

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
      elsif (inverse = _inverse_singular(record, [:belongs_to, :has_one]))
        record.public_send("#{inverse.name}=", self) unless _linked_from?(record, inverse)
      end
    end

    # +record+ was just removed from this record's has_many +via+: drop its link back here
    def _remove_backlink(record, via)
      if (name = _inverse_has_many_name(record, except: via))
        record.public_send(name).remove(self)
      elsif (inverse = _inverse_singular(record, [:belongs_to, :has_one]))
        record.public_send("#{inverse.name}=", nil) if _linked_from?(record, inverse)
      end
    end

    protected

    # every association on +record+ that can point back to this model. A polymorphic belongs_to
    # can point to any model, so it's always one.
    def _inverse_associations(record)
      record.get_associations.filter_map do |assoc|
        options = assoc[:options]
        # compared as classes, so that models inside a module match too (:board is Epsilon::Board)
        points_here = options[:polymorphic] || record.class.association_target(assoc) == self.class
        next unless points_here

        name = (options[:as] || assoc[:foreign_models] || assoc[:foreign_model]).to_sym
        Inverse.new(assoc[:type], name, !!options[:polymorphic])
      end
    end

    # name of the has_many on +record+ that points back to this model, e.g. :comments (or :replies with :as).
    # +except+ is the association the link is made through: on the same model it isn't its own inverse
    def _inverse_has_many_name(record, except: nil)
      names = _inverse_associations(record).select { |inverse| inverse.type == :has_many }.map(&:name)
      names.delete(except.to_sym) if except && record.class == self.class
      names.first
    end

    # the first association of +types+ (:belongs_to, :has_one) on +record+ that points back to this model;
    # one naming this model wins over a polymorphic one. +except+ is the association the link is made
    # through: on the same model it isn't its own inverse
    def _inverse_singular(record, types, except: nil)
      candidates = _inverse_associations(record).select { |inverse| types.include?(inverse.type) }
      candidates.reject! { |inverse| inverse.name == except.to_sym } if except && record.class == self.class
      candidates.reject(&:polymorphic).first || candidates.first
    end

    # whether another association of this model points to the same model as association +name+
    # (Album's has_one :photo, as: :front_photo and has_many :photos): then the other model's single
    # link back (photo.album) can't tell which one it belongs to
    def _shares_target?(name)
      own = self.class.associations.detect { |assoc| self.class.association_name(assoc) == name.to_sym }
      target = self.class.association_target(own)
      self.class.associations.any? do |assoc|
        !assoc.equal?(own) && !assoc[:options][:polymorphic] && self.class.association_target(assoc) == target
      end
    end

    def _inverse_singular_name(record, types)
      _inverse_singular(record, types)&.name
    end

    # whether +record+'s single link +inverse+ points to this record: by id, and for a polymorphic link by
    # type too (each model counts its own ids, so a book and a giftcard can both be 1)
    def _linked_from?(record, inverse)
      prefix = record.class.key_prefix
      if inverse.polymorphic
        type, id = RedisOrm.redis.mget(Keys.polymorphic_type(prefix, record.id, inverse.name),
                                       Keys.polymorphic_id(prefix, record.id, inverse.name))
        type == model_name.singular && id == @id.to_s
      else
        RedisOrm.redis.get(Keys.association(prefix, record.id, inverse.name)) == @id.to_s
      end
    end

    def _same_record?(a, b)
      !a.nil? && !b.nil? && a.model_name.singular == b.model_name.singular && a.id.to_s == b.id.to_s
    end

    # drops the link that +record+ keeps back to this one, when this one stops pointing to +record+
    def _unlink_from(record)
      if (name = _inverse_has_many_name(record))
        _redis_writes.zrem(Keys.association(record.class.key_prefix, record.id, name), @id)
        _remove_index_entries(Keys.association(record.class.key_prefix, record.id, model_name.plural))
      elsif (inverse = _inverse_singular(record, [:belongs_to, :has_one])) && _linked_from?(record, inverse)
        # only if it still points to us; going through the setter also cleans its reference index
        record.public_send("#{inverse.name}=", nil)
      end
    end

    # this record is being destroyed: remove it from every list +record+ keeps of this model,
    # and clear +record+'s single links, but only the ones that point to this record
    # (in a thread, a reply's own parent link must survive when the reply's reply is destroyed)
    def _unlink_destroyed_from(record)
      inverses = _inverse_associations(record)

      inverses.each do |inverse|
        if inverse.type == :has_many
          _redis_writes.zrem(Keys.association(record.class.key_prefix, record.id, inverse.name), @id)
        elsif _linked_from?(record, inverse)
          # through the setter, so +record+'s reference index (and both polymorphic keys) is cleaned up too
          record.public_send("#{inverse.name}=", nil)
        end
      end

      # many-to-many: this record's index entries under +record+ ("category:1:articles:...")
      if inverses.any? { |inverse| inverse.type == :has_many }
        _remove_index_entries(Keys.association(record.class.key_prefix, record.id, model_name.plural))
      end
    end
  end
end
