module RedisOrm
  # an index declared with *index* (or by *belongs_to/has_one ..., :index => true*, then reference: true);
  # +name+ is a property name, or an Array of them for a compound index
  class Index
    attr_accessor :name, :options

    def initialize(name, options)
      @name = name
      @options = options
    end
  end
end
