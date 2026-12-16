module RedisOrm
  module Associations
    module HasMany
      # user.avatars => user:1:avatars => [1, 22, 234] => Avatar.find([1, 22, 234])
      # options
      #   *:dependant* key: either *destroy* or *nullify* (default)
      def has_many(foreign_models, options = {})
        associations << {:type => :has_many, :foreign_models => foreign_models, :options => options}

        foreign_models_name = options[:as] ? options[:as].to_sym : foreign_models.to_sym

        define_method foreign_models_name.to_sym do
          Associations::HasManyProxy.new(self, foreign_models, options)
        end

        # user = User.find(1)
        # user.avatars = [Avatar.find(23)] => user:1:avatars => [23]
        # the avatars that were there before and aren't in the new list are unlinked;
        # it's the same as removing them and adding the new ones with <<
        define_method "#{foreign_models_name}=" do |records|
          public_send(foreign_models_name).replace(records)
        end
      end
    end
  end
end
