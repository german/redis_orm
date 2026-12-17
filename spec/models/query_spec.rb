require File.dirname(File.expand_path(__FILE__)) + '/../spec_helper.rb'

# #all / #find options, read the same way by a model and by a has_many (RedisOrm::Query)
describe "Queries" do
  describe "on a model" do
    before(:each) do
      @users = %w[a b c d e].map { |name| SortableUser.create(name: name, age: 30) }
    end

    it "skips +offset+ records without a +limit+" do
      expect(SortableUser.all(offset: 3).map(&:name)).to eq(%w[d e])
      expect(SortableUser.all(order: :desc, offset: 3).map(&:name)).to eq(%w[b a])
      expect(SortableUser.all(order: [:age], offset: 3).size).to eq(2)
    end

    it "returns nothing for limit 0" do
      expect(SortableUser.all(limit: 0)).to eq([])
      expect(SortableUser.all(order: [:name, :asc], limit: 0)).to eq([])
    end

    it "finds the last record by a property, not by time" do
      SortableUser.create(name: "0 is first by name", age: 30) # newest, smallest name

      expect(SortableUser.find(:last, order: [:name, :asc]).name).to eq("e")
      expect(SortableUser.find(:last, order: [:name, :desc]).name).to eq("0 is first by name")
      expect(SortableUser.find(:first, order: [:name, :desc]).name).to eq("e")
    end

    it "returns a list for a unique index too" do
      robert = CustomUser.create(first_name: "Robert", last_name: "Plant")

      expect(CustomUser.find(:all, conditions: {first_name: "Robert", last_name: "Plant"})).to eq([robert])
      expect(CustomUser.find(:first, conditions: {first_name: "Robert", last_name: "Plant"})).to eq(robert)
      expect(CustomUser.find(:all, conditions: {first_name: "Nobody", last_name: "Here"})).to eq([])
    end
  end

  describe "on a has_many" do
    before(:each) do
      @user = User.create(name: "owner")
      @comments = %w[c1 c2 c3 c4].map { |text| Comment.create(text: text) }
      @user.comments << @comments
    end

    it "skips +offset+ records without a +limit+" do
      expect(@user.comments.all(offset: 2).map(&:text)).to eq(%w[c3 c4])
    end

    it "finds by conditions, first and last" do
      @comments.first.update_attribute(:moderated, true)

      expect(@user.comments.find(:all, conditions: {moderated: true}).map(&:text)).to eq(%w[c1])
      expect(@user.comments.find(:first, conditions: {moderated: false}).text).to eq("c2")
      expect(@user.comments.find(:last, conditions: {moderated: false}).text).to eq("c4")
    end
  end

  describe "ActiveModel conversion" do
    it "uses [id] as the key, like ActiveModel expects" do
      user = User.create(name: "key")

      expect(user.to_key).to eq([user.id])
      expect(user.to_param).to eq(user.id.to_s)
      expect(User.new.to_key).to be_nil
    end
  end
end
