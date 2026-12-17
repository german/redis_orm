module RedisOrm
  class << self
    attr_writer :logger, :redis

    #   RedisOrm.configure do |config|
    #     config.redis = Redis.new(url: ENV["REDIS_URL"])
    #     config.logger = Rails.logger
    #   end
    def configure
      yield self
    end

    # the connection every model uses; falls back to the $redis global older apps set up
    def redis
      @redis || $redis || raise(Error, "no Redis connection: set RedisOrm.redis = Redis.new(...)")
    end

    # warnings about data that couldn't be read back properly; set it to Rails.logger in a Rails app
    def logger
      @logger ||= Logger.new($stderr, level: Logger::WARN, progname: "redis_orm")
    end
  end
end
