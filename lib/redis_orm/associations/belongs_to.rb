module RedisOrm
  module Associations
    module BelongsTo
      # class Avatar < RedisOrm::Base
      #   belongs_to :user
      # end 
      #
      # class User < RedisOrm::Base
      #   has_many :avatars
      # end 
      #
      # avatar.user => avatar:234:user => 1 => User.find(1)
      def belongs_to(foreign_model, options = {})
        associations << {
          type: :belongs_to,
          foreign_model: foreign_model,
          options: options
        }

        foreign_model_name = options[:as] ? options[:as].to_sym : foreign_model.to_sym

        if options[:index]
          indices << Index.new(foreign_model_name, {reference: true})
        end
        
        define_method foreign_model_name do
          key = Keys.association(self.class.key_prefix, @id, foreign_model_name)

          # read through the batch, so a link changed earlier in the same operation reads as changed
          if options[:polymorphic]
            model_type = WriteBatch.get(Keys.polymorphic_type(self.class.key_prefix, @id, foreign_model_name))
            if model_type
              (RedisOrm::Base.model_for(model_type) || model_type.to_s.camelize.constantize).find(WriteBatch.get(Keys.polymorphic_id(self.class.key_prefix, @id, foreign_model_name)))
            end
          else
            # find model even if it's in some module
            model = RedisOrm::Base.model_for(foreign_model, self.class) || foreign_model.to_s.camelize.constantize
            model.find(WriteBatch.get(key))
          end
        end
  
        # look = Look.create :title => 'test'
        # look.user = User.find(1) => look:23:user => 1
        define_method "#{foreign_model_name}=" do |assoc_with_record|
          # links are keyed by id, so there's nothing to store before the record is saved
          # (*create* assigns associations again right after saving)
          return if id.nil?

          # this link, the new record's link back and the old record's unlinking, in one MULTI/EXEC
          WriteBatch.run do
            # we need to store this to clear old association later
            old_assoc = self.send(foreign_model_name)
            key = Keys.association(self.class.key_prefix, id, foreign_model_name)

            # find model even if it's in some module
            full_model_scope = RedisOrm::Base.model_for(foreign_model, self.class)

            if options[:polymorphic]
              if assoc_with_record.nil?
                WriteBatch.writer.del(Keys.polymorphic_type(self.class.key_prefix, id, foreign_model_name),
                                      Keys.polymorphic_id(self.class.key_prefix, id, foreign_model_name))
              else
                # the type names the model (not its key prefix), so it can be found again
                WriteBatch.writer.set(Keys.polymorphic_type(self.class.key_prefix, id, foreign_model_name), assoc_with_record.model_name.singular)
                WriteBatch.writer.set(Keys.polymorphic_id(self.class.key_prefix, id, foreign_model_name), assoc_with_record.id)
              end
            else
              allowed_models = [foreign_model.to_s, full_model_scope&.model_name&.singular].compact
              if assoc_with_record.nil?
                WriteBatch.writer.del(key)
              elsif allowed_models.include?(assoc_with_record.model_name.singular)
                WriteBatch.writer.set(key, assoc_with_record.id)
              else
                raise TypeMismatchError
              end
            end

            # the reference index of this association ("note:owner:<user id>") holds ids of *this* model
            _update_reference_index(foreign_model_name, old_assoc, assoc_with_record)

            # the old associated record should stop pointing back to this one (e.g. 'node.owner = nil')
            _unlink_from(old_assoc) if old_assoc && !_same_record?(old_assoc, assoc_with_record)

            if assoc_with_record
              # create the backlink if *assoc_with_record* declares has_many/has_one to this model
              # and doesn't hold this record yet (in order not to provoke recursion)
              if (name = _inverse_has_many_name(assoc_with_record))
                key = Keys.association(assoc_with_record.class.key_prefix, assoc_with_record.id, name)
                assoc_with_record.public_send(name) << self unless WriteBatch.member?(key, id)
              elsif (name = _inverse_singular_name(assoc_with_record, [:has_one])) && assoc_with_record.public_send(name).nil?
                assoc_with_record.public_send("#{name}=", self)
              end
            end
          end
        end
      end
    end
  end
end
