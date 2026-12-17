module RedisOrm
  # base class of every error raised by RedisOrm
  class Error < StandardError
  end

  # it's raised when found request was initiated on the property/properties which have no index on it
  class NotIndexFound < Error
  end

  class RecordNotFound < Error
  end

  class TypeMismatchError < Error
  end

  class ArgumentsMismatch < Error
  end

  # raised by #save! and .create! when validations fail
  class RecordInvalid < Error
    attr_reader :record

    def initialize(record)
      @record = record
      super("Validation failed: #{record.errors.full_messages.join(', ')}")
    end
  end

  # raised by #save! and .create! when a before_* callback throws :abort
  class RecordNotSaved < Error
    attr_reader :record

    def initialize(message, record = nil)
      @record = record
      super(message)
    end
  end

  # raised by #destroy! when a before_destroy callback throws :abort
  class RecordNotDestroyed < Error
    attr_reader :record

    def initialize(message, record = nil)
      @record = record
      super(message)
    end
  end
end
