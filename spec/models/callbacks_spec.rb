require 'spec_helper.rb'

describe "check callbacks" do
  it "should fire after_create/after_destroy callbacks" do
    user = User.create(first_name: "Robert", last_name: "Pirsig")
    expect($redis.zrank("users:sorted_by_rating", user.id)).to eq(0)

    comment = Comment.create :text => "First!"
    user.comments << comment

    u = User.first
    expect(u.id).to eq(user.id)
    expect(u.comments.count).to eq(1)
    
    u.destroy
    expect(u.comments.count).to eq(0)
  end

  it "should fire before_create/before_destroy callbacks" do
    c = CutoutAggregator.create
    expect(CutoutAggregator.count).to eq(1)

    Cutout.create filename: "1.jpg"
    Cutout.create filename: "2.jpg"
    expect(CutoutAggregator.last.revision).to eq(2)
    
    Cutout.last.destroy
    Cutout.last.destroy
    expect(CutoutAggregator.count).to eq(0)
  end

  it "should fire after_save/before_save callbacks" do
    comment = Comment.new text: "      Trim meeee !   "
    comment.save
    expect(Comment.first.text).to eq("Trim meeee !")

    user = User.new first_name: "Robert", last_name: "Pirsig"
    user.save
    expect(user.karma).to eq(1000)

    user.comments << comment
    expect(user.comments.count).to eq(1)

    c = Comment.first
    c.update_attributes text: "Another brick in the wall"

    expect(User.first.karma).to eq(975)
  end
end
