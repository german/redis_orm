module RedisOrm
  # Write commands collected during a save or destroy and sent together in one MULTI/EXEC,
  # so a record is never left half written (and it's one round trip instead of dozens).
  #
  # Only writes are collected: inside MULTI a command's reply arrives at EXEC, so anything whose
  # answer the code needs (GET, ZRANK, INCR, ...) is still sent to redis right away.
  class WriteBatch
    COMMANDS = %i[set del hset hdel zadd zrem expire].freeze

    def initialize
      @commands = []
    end

    COMMANDS.each do |name|
      define_method(name) do |*args, **kwargs|
        @commands << [name, args, kwargs]
        nil
      end
    end

    def commit(redis = RedisOrm.redis)
      return if @commands.empty?

      redis.multi do |transaction|
        @commands.each { |name, args, kwargs| transaction.public_send(name, *args, **kwargs) }
      end
    end
  end
end
