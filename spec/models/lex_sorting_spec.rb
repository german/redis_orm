require File.dirname(File.expand_path(__FILE__)) + '/../spec_helper.rb'

# sortable String properties are kept in a sorted set (all scores 0, so redis orders the members
# by their bytes) instead of a list kept in order by hand
describe "Sorting by String properties" do
  def names(order, **options)
    SortableUser.find(:all, order: [:name, order], **options).map(&:name)
  end

  it "stores them in a sorted set" do
    SortableUser.create(name: "Abe", age: 30)

    expect($redis.type("sortable_user:name_ids")).to eq("zset")
    expect($redis.type("sortable_user:age:30:name_ids")).to eq("zset")
  end

  it "sorts any number of values, whatever order they were saved in" do
    words = %w[pear apple fig banana kiwi cherry date grape lemon mango nectarine olive quince
               raspberry strawberry tangerine ugli vanilla watermelon apricot blueberry]
    words.each { |word| SortableUser.create(name: word) }

    expect(names(:asc)).to eq(words.sort)
    expect(names(:desc)).to eq(words.sort.reverse)
  end

  it "compares whole values, including the part after a colon" do
    %w[a:z a:b].each { |name| SortableUser.create(name: name) }

    expect(names(:asc)).to eq(%w[a:b a:z])
  end

  it "puts a value before longer values that start with it" do
    ["Abe0", "Abe Lincoln", "Abe"].each { |name| SortableUser.create(name: name) }

    expect(names(:asc)).to eq(["Abe", "Abe Lincoln", "Abe0"])
  end

  it "returns exactly +limit+ records from +offset+" do
    %w[a b c d e].each { |name| SortableUser.create(name: name) }

    expect(names(:asc, limit: 2, offset: 1)).to eq(%w[b c])
    expect(names(:desc, limit: 2, offset: 1)).to eq(%w[d c])
    expect(names(:asc, offset: 3)).to eq(%w[d e])
    expect(names(:desc, limit: 2)).to eq(%w[e d])
  end

  it "keeps the order when a value changes" do
    abe, _dan, _tom = %w[Abe Dan Tom].map { |name| SortableUser.create(name: name, age: 30) }

    abe.update_attribute(:name, "Zed")

    expect(names(:asc)).to eq(%w[Dan Tom Zed])
    expect(SortableUser.find(:all, conditions: {age: 30}, order: [:name, :desc]).map(&:name)).to eq(%w[Zed Tom Dan])
  end

  it "writes no sorted entry when a create fails halfway" do
    allow_any_instance_of(SortableUser).to receive(:_save_new_indices).and_raise("boom")

    expect { SortableUser.create(name: "half") }.to raise_error("boom")

    expect($redis.exists?("sortable_user:name_ids")).to be(false)
  end

  it "sorts negative numbers too" do
    [3, -5, 0].each { |age| SortableUser.create(name: "n#{age}", age: age) }

    expect(SortableUser.find(:all, order: [:age, :asc]).map(&:age)).to eq([-5, 0, 3])
    expect(SortableUser.find(:all, order: [:age, :desc]).map(&:age)).to eq([3, 0, -5])
  end

  describe ".rebuild_sortable_indices!" do
    it "turns lists written by older versions into sorted sets" do
      abe = SortableUser.create(name: "Abe", age: 30)
      dan = SortableUser.create(name: "Dan", age: 30)
      # the layout older versions wrote: a list of "value:id", kept in order
      %w[sortable_user:name_ids sortable_user:age:30:name_ids].each do |key|
        $redis.del(key)
        $redis.rpush(key, ["Abe:#{abe.id}", "Dan:#{dan.id}"])
      end

      SortableUser.rebuild_sortable_indices!

      expect($redis.type("sortable_user:name_ids")).to eq("zset")
      expect($redis.type("sortable_user:age:30:name_ids")).to eq("zset")
      expect(names(:desc)).to eq(%w[Dan Abe])
      expect(SortableUser.find(:all, conditions: {age: 30}, order: [:name, :asc]).map(&:name)).to eq(%w[Abe Dan])
    end
  end
end
