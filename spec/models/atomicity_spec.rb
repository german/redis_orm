require 'spec_helper.rb'

# increment!/decrement! add in redis (HINCRBY), so updates made at the same time all count
describe "atomic increments" do
  # Runs the block (given the process number) in +count+ processes at once, each with its own
  # connection, and waits for them.
  # Processes, not threads: they run in parallel, while threads mostly take turns, so a lost update
  # would rarely show with threads.
  def in_processes(count, &block)
    pids = count.times.map do |number|
      fork do
        RedisOrm.redis = Redis.new(host: 'localhost')
        block.call(number)
        exit!(0) # skip RSpec's at_exit hooks in the child
      rescue Exception # rubocop:disable Lint/RescueException -- any failure, RSpec's included, ends the child
        exit!(1)
      end
    end
    statuses = pids.map { |pid| Process.wait2(pid).last }
    expect(statuses).to all(be_success)
  end

  it "counts every increment made by many processes at once" do
    article = Article.create(title: "many processes", karma: 1)

    in_processes(8) { 50.times { Article.find(article.id).increment!(:karma) } }

    expect(Article.find(article.id).karma).to eq(401)
  end

  it "counts increments and decrements made by many processes at once" do
    article = Article.create(title: "up and down", karma: 10)

    # 4 processes add 2, 25 times each, while 4 others take 1 away, 50 times each
    in_processes(8) do |number|
      if number.even?
        25.times { Article.find(article.id).increment!(:karma, 2) }
      else
        50.times { Article.find(article.id).decrement!(:karma) }
      end
    end

    expect(Article.find(article.id).karma).to eq(10)
  end

  it "returns the record with the new value, which is not an unsaved change" do
    article = Article.create(title: "one", karma: 1)

    expect(article.increment!(:karma, 5)).to be(article)
    expect(article.karma).to eq(6)
    expect(article.karma_changed?).to be(false)
    expect(article.decrement!(:karma, 2).karma).to eq(4)
  end

  it "adds to Float properties too" do
    user = User.create(name: "float", wage: 1.5)

    user.increment!(:wage, 0.25)

    expect(user.wage).to eq(1.75)
    expect(User.find(user.id).wage).to eq(1.75)
  end

  it "refuses what it can't do atomically or at all" do
    user = User.create(name: "refused", age: 30)

    expect { user.increment!(:age) }.to raise_error(RedisOrm::Error, /index/)              # indexed
    expect { SortableUser.create(name: "s").increment!(:wage) }.to raise_error(RedisOrm::Error, /sortable/)
    expect { user.increment!(:name) }.to raise_error(RedisOrm::Error, /Integer or Float/)
    expect { user.increment!(:no_such_property) }.to raise_error(RedisOrm::Error, /no property/)
    expect { User.new(name: "new").increment!(:karma) }.to raise_error(RedisOrm::RecordNotSaved)
    expect(User.find(user.id).age).to eq(30)
  end
end
