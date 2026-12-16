module RedisOrm
  module Associations
    module HasOne
      # user.avatars => user:1:avatars => [1, 22, 234] => Avatar.find([1, 22, 234])
      # *options* is a hash and can hold:
      #   *:as* key
      #   *:dependant* key: either *destroy* or *nullify* (default)
      def has_one(foreign_model, options = {})
        associations << {
          type: :has_one,
          foreign_model: foreign_model,
          options: options
        }

        foreign_model_name = if options[:as]
          options[:as].to_sym
        else
          foreign_model.to_sym
        end

        if options[:index]
          indices << Index.new(foreign_model_name, {reference: true})
        end
        
        define_method foreign_model_name do
          foreign_model.to_s.camelize.constantize.find(RedisOrm.redis.get(Keys.association(self.class.key_prefix, @id, foreign_model_name)))
        end     

        # profile = Profile.create :title => 'test'
        # user.profile = profile => user:23:profile => 1
        define_method "#{foreign_model_name}=" do |assoc_with_record|
          # links are keyed by id, so there's nothing to store before the record is saved
          # (*create* assigns associations again right after saving)
          return if id.nil?

          # we need to store this to clear old associations later
          old_assoc = self.send(foreign_model_name)

          reference_key = Keys.association(self.class.key_prefix, id, foreign_model_name)

          if assoc_with_record.nil?
            RedisOrm.redis.del(reference_key)
          elsif assoc_with_record.model_name.singular == foreign_model.to_s
            RedisOrm.redis.set(reference_key, assoc_with_record.id)
            set_expire_on_reference_key(reference_key)
          else
            raise TypeMismatchError
          end
          
          # the reference index of this association ("user:profile:<profile id>") holds ids of *this* model
          _update_reference_index(foreign_model_name, old_assoc, assoc_with_record)

          if !options[:as]
            # the old associated record should stop pointing back to this one
            _unlink_from(old_assoc) if old_assoc && !_same_record?(old_assoc, assoc_with_record)

            if assoc_with_record
              # create the backlink if *assoc_with_record* declares belongs_to/has_one/has_many to this model
              # and doesn't point anywhere yet (in order not to provoke recursion)
              if (name = _inverse_singular_name(assoc_with_record, [:belongs_to, :has_one]))
                assoc_with_record.public_send("#{name}=", self) if assoc_with_record.public_send(name).nil?
              elsif (name = _inverse_has_many_name(assoc_with_record))
                key = Keys.association(assoc_with_record.class.key_prefix, assoc_with_record.id, name)
                assoc_with_record.public_send(name) << self unless RedisOrm.redis.zrank(key, id)
              end
            end
          end
        end
      end
    end
  end
end
