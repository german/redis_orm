module RedisOrm
  # Write commands collected during one operation (a save, a destroy, an association change) and sent
  # together in one MULTI/EXEC, so nothing is left half written (and it's one round trip instead of dozens).
  #
  # The batch belongs to the current thread (fiber, to be exact): everything the operation sets off joins
  # it: the other record's side of a link, records unlinked or destroyed along the way, their indices.
  #
  # Only writes are collected: inside MULTI a command's reply arrives at EXEC, so anything whose answer
  # the code needs (GET, ZRANK, INCR, ...) is still sent to redis right away. Association links (strings
  # and sorted sets) are read through the batch, with the writes queued so far applied (see .get,
  # .member?, .members_newest_first): the checks that stop two associations from linking each other
  # back forever depend on it. Hashes aren't: within the batch, records read as they are in redis.
  class WriteBatch
    COMMANDS = %i[set del hset hdel zadd zrem expire].freeze
    THREAD_KEY = :redis_orm_write_batch

    class << self
      # the batch of the operation in progress in this thread, if any
      def current
        Thread.current[THREAD_KEY]
      end

      # where writes go: the current batch, or straight to redis
      def writer
        current || RedisOrm.redis
      end

      # Writes made inside the block are sent together in one MULTI/EXEC when it ends, or not at all if
      # it raises (then +on_abort+ is called). A call inside another one joins its batch: its writes are
      # sent, and its +on_abort+ is called, with the outer one's.
      # Redis doesn't roll back: if a command fails while EXEC runs (e.g. WRONGTYPE), the others still apply.
      def run(on_abort: nil)
        if (batch = current)
          batch.on_abort(&on_abort) if on_abort
          return yield
        end

        batch = Thread.current[THREAD_KEY] = new
        batch.on_abort(&on_abort) if on_abort
        begin
          result = yield
        rescue StandardError
          batch.abort
          raise
        ensure
          Thread.current[THREAD_KEY] = nil
        end
        batch.commit
        result
      end

      # GET, seeing the writes of the current batch
      def get(key)
        current ? current.get(key) : RedisOrm.redis.get(key)
      end

      # MGET, seeing the writes of the current batch
      def mget(*keys)
        current ? keys.map { |key| current.get(key) } : RedisOrm.redis.mget(*keys)
      end

      # whether sorted set +key+ holds +member+, seeing the writes of the current batch
      def member?(key, member)
        current ? current.member?(key, member) : !RedisOrm.redis.zscore(key, member).nil?
      end

      # ids in a has_many list (scored by the time they were added), newest first,
      # seeing the writes of the current batch
      def members_newest_first(key)
        current ? current.members_newest_first(key) : stored_members_newest_first(key)
      end

      def stored_members_newest_first(key)
        RedisOrm.redis.zrevrangebyscore(key, Time.now.to_f, 0)
      end
    end

    def initialize
      @commands = []
      @abort_callbacks = []
      @strings = {} # key => the value set, or nil once deleted
      @zsets = {}   # key => {cleared: deleted first?, members: {member => added (true) or removed (false)}}
    end

    (COMMANDS - %i[set del zadd zrem]).each do |name|
      define_method(name) { |*args, **kwargs| _queue(name, args, kwargs) }
    end

    def set(key, value, **options)
      @strings[key] = value.to_s
      _queue(:set, [key, value], options)
    end

    def del(*keys)
      keys.flatten.each do |key|
        @strings[key] = nil
        @zsets[key] = {cleared: true, members: {}}
      end
      _queue(:del, keys, {})
    end

    # one member at a time, as the library calls it
    def zadd(key, score, member, **options)
      _track_member(key, member, true)
      _queue(:zadd, [key, score, member], options)
    end

    def zrem(key, member)
      _track_member(key, member, false)
      _queue(:zrem, [key, member], {})
    end

    def on_abort(&callback)
      @abort_callbacks << callback
    end

    def abort
      @abort_callbacks.each(&:call)
    end

    def commit(redis = RedisOrm.redis)
      return if @commands.empty?

      redis.multi do |transaction|
        @commands.each { |name, args, kwargs| transaction.public_send(name, *args, **kwargs) }
      end
    end

    def get(key)
      @strings.key?(key) ? @strings[key] : RedisOrm.redis.get(key)
    end

    def member?(key, member)
      zset = @zsets[key]
      state = zset && zset[:members][member.to_s]
      return state unless state.nil?
      return false if zset && zset[:cleared]

      !RedisOrm.redis.zscore(key, member).nil?
    end

    def members_newest_first(key)
      zset = @zsets[key]
      return self.class.stored_members_newest_first(key) unless zset

      stored = zset[:cleared] ? [] : self.class.stored_members_newest_first(key)
      added = zset[:members].select { |_, present| present }.keys.reverse # the last added is the newest
      removed = zset[:members].reject { |_, present| present }.keys
      added + (stored - added - removed)
    end

    private

    def _queue(name, args, kwargs)
      @commands << [name, args, kwargs]
      nil
    end

    def _track_member(key, member, present)
      members = (@zsets[key] ||= {cleared: false, members: {}})[:members]
      members.delete(member.to_s) # re-adding moves it to the newest end
      members[member.to_s] = present
    end
  end
end
