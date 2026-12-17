require 'spec_helper.rb'

describe "check associations" do
  it "should return correct _changes array" do
    user = User.new name: "german"
    # expect(user.name_changed?).to be_falsey
    
    expect(user.name_change).to eq([nil, "german"])
    user.save
    
    expect(user.name_change).to eq(nil)
    user.name = "germaninthetown"
    expect(user.name_change).to eq(["german", "germaninthetown"])
    expect(user.name_changed?).to be_truthy
    user.save

    # a record loaded from redis has no changes until something is assigned
    user = User.first
    expect(user.name).to eq("germaninthetown")
    expect(user.name_changed?).to be_falsey
    expect(user.name_change).to eq(nil)
    user.name = "german"
    expect(user.name_changed?).to be_truthy
    expect(user.name_change).to eq(["germaninthetown", "german"])
  end
end
