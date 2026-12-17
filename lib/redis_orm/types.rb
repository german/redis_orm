module RedisOrm
  # there is no Boolean class in Ruby, so properties declared as RedisOrm::Boolean hold true or false
  class Boolean; end # rubocop:disable Lint/EmptyClass -- only a name to declare properties with

  # How a property's value is written to Redis, read back, and scored in a sortable set, in one place,
  # so that writing and reading stay in step. +type+ is the property's class name as declared
  # ("Integer", "RedisOrm::Boolean", ...).
  module Types
    module_function

    # the value stored in the record's hash
    def serialize(type, value)
      case type
      when 'Integer'
        value.to_i
      when 'Float'
        value.to_f
      when 'RedisOrm::Boolean'
        (value == "false" || value == false) ? 'false' : 'true'
      when /Array|Hash/
        # the json library itself, not ActiveSupport's to_json (ActiveSupport 7.2's fails with json 3)
        JSON.generate(value)
      else # String, Time, DateTime, Date
        value.to_s
      end
    end

    # the value read back from the record's hash; a value that can't be read as +type+ is replaced by a
    # default and logged (+context+, e.g. "User#created_at", says where it came from)
    def deserialize(type, value, context: nil)
      case type
      when 'Time'
        with_fallback(type, value, Time.now, context) { value.to_s.to_time(:local) }
      when 'DateTime'
        with_fallback(type, value, DateTime.now, context) { ::DateTime.parse(value.to_s, false) }
      when 'Integer'
        value.to_i
      when 'Float'
        value.to_f
      when 'RedisOrm::Boolean'
        (value == "false" || value == false) ? false : true
      when 'Array'
        with_fallback(type, value, [], context) { JSON.parse(value) }
      when 'Hash'
        with_fallback(type, value, {}, context) { JSON.parse(value) }
      else
        value.to_s
      end
    end

    # the score of a record in a sortable property's sorted set (String properties score 0 and sort by value instead)
    def score(type, value)
      case type
      when 'RedisOrm::Boolean'
        (value == false || value == "false") ? 0.0 : 1.0
      when 'Time', 'DateTime'
        value.respond_to?(:to_time) ? value.to_time.to_f : 0.0
      else
        value.to_f
      end
    end

    def with_fallback(type, value, fallback, context)
      yield
    rescue ArgumentError, TypeError, JSON::ParserError => e
      unless value.blank?
        RedisOrm.logger.warn("#{context}: can't read #{value.inspect} as #{type} (#{e.message}), using #{fallback.inspect}")
      end
      fallback
    end
    private_class_method :with_fallback
  end
end
