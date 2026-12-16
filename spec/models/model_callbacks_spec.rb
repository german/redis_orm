require 'spec_helper.rb'

CALLBACK_EVENTS = %i[
  before_save after_save before_create after_create
  before_update after_update before_destroy after_destroy
].freeze

describe "model callbacks" do
  # defined here rather than in spec/classes: registering callbacks used to raise at class load time
  # for multi-word model names, which would have stopped the whole suite from loading
  before(:all) do
    unless defined?(AuditedItem)
      klass = Class.new(RedisOrm::Base)
      Object.const_set(:AuditedItem, klass) # a multi-word name on purpose ("audited_item")
      klass.class_eval do
        property :title, String
        attr_accessor :halt_at, :fail_at

        def log
          @log ||= []
        end

        CALLBACK_EVENTS.each do |event|
          public_send(event, :"record_#{event}")

          define_method(:"record_#{event}") do
            log << event
            raise "boom in #{event}" if fail_at == event
            throw :abort if halt_at == event
          end
        end

        after_save :record_block_callback, if: -> { title == "conditional" }

        def record_block_callback
          log << :conditional_after_save
        end
      end
    end
  end

  it "can be registered on a model with a multi-word name" do
    expect(AuditedItem.new.respond_to?(:record_before_save)).to be true
  end

  it "runs save and create callbacks once each, in order, on the instance" do
    item = AuditedItem.create title: "new"

    expect(item).to be_persisted
    expect(item.log).to eq([:before_save, :before_create, :after_create, :after_save])
  end

  it "runs save and update callbacks on update" do
    item = AuditedItem.create title: "new"
    item.log.clear

    item.update_attribute :title, "changed"

    expect(item.log).to eq([:before_save, :before_update, :after_update, :after_save])
    expect(AuditedItem.find(item.id).title).to eq("changed")
  end

  it "runs destroy callbacks" do
    item = AuditedItem.create title: "new"
    item.log.clear

    item.destroy

    expect(item.log).to eq([:before_destroy, :after_destroy])
    expect(AuditedItem.count).to eq(0)
  end

  it "supports conditional callbacks" do
    item = AuditedItem.create title: "conditional"

    expect(item.log.last).to eq(:conditional_after_save)
  end

  it "stops saving when before_save throws :abort" do
    item = AuditedItem.new title: "new"
    item.halt_at = :before_save

    expect(item.save).to be false
    expect(item).not_to be_persisted
    expect(item.id).to be_nil
    expect(AuditedItem.count).to eq(0)
    expect(item.log).to eq([:before_save])
  end

  it "stops creating when before_create throws :abort, without running after_save" do
    item = AuditedItem.new title: "new"
    item.halt_at = :before_create

    expect(item.save).to be false
    expect(item).not_to be_persisted
    expect(AuditedItem.count).to eq(0)
    expect(item.log).to eq([:before_save, :before_create])
  end

  it "does not update when before_update throws :abort" do
    item = AuditedItem.create title: "new"
    item.halt_at = :before_update

    expect(item.update_attribute(:title, "changed")).to be false
    expect(AuditedItem.find(item.id).title).to eq("new")
  end

  it "does not destroy when before_destroy throws :abort" do
    item = AuditedItem.create title: "new"
    item.halt_at = :before_destroy

    expect(item.destroy).to be false
    expect(AuditedItem.count).to eq(1)
  end

  it "lets errors raised in callbacks propagate" do
    item = AuditedItem.new title: "new"
    item.fail_at = :before_save

    expect { item.save }.to raise_error(RuntimeError, "boom in before_save")
    expect(AuditedItem.count).to eq(0)
  end
end
