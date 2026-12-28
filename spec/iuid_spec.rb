# frozen_string_literal: true

require File.expand_path(File.join(File.dirname(__FILE__), 'spec_helper'))

describe 'Iuid' do
  context 'with config' do
    before(:each) do
      expect_any_instance_of(Iuid).to receive(:read_config).and_return(test_config)
    end
    let!(:iuid) do
      Iuid.new
    end

    describe 'get' do
      it 'should return nil as default' do
        expect(iuid.get('get_test')).to be_nil
      end
    end

    describe 'create' do
      it 'should create a new uid if not yet present' do
        expect(iuid.get('create_test')).to be_nil
        expect(iuid.create('create_test', 'global')).to eql(100)
        expect(iuid.get('create_test')).to eql(100)
      end

      it 'should increase the next uid by one' do
        expect(iuid.get('create_test2')).to be_nil

        expect(iuid.create('create_test2', 'global')).to eql(100)
        expect(iuid.get('create_test2')).to eql(100)

        expect(iuid.create('create_test3', 'global')).to eql(101)
        expect(iuid.get('create_test3')).to eql(101)
      end

      it 'should raise an exception if the next category is reached' do
        expect(iuid.create('create_test4', 'global2')).to eql(200)
        expect { iuid.create('create_test5', 'global2') }.to raise_error(StandardError)
      end

      it 'should not create an existing uid' do
        expect(iuid.set('double_test1', 100)).to eql(100)
        expect(iuid.create('double_test2', 'global')).to eql(101)
      end

      it 'should not create an uid > 4294967295' do
        expect(iuid.create('max_test1', 'max')).to eql(4294967295)
        expect { iuid.create('max_test2', 'max') }.to raise_error(StandardError)
      end
    end

    describe 'set' do
      it 'should set an uid and return it' do
        expect(iuid.get('set_test1')).to be_nil
        expect(iuid.set('set_test1', 100)).to eql(100)
        expect(iuid.get('set_test1')).not_to be_nil
        expect(iuid.get('set_test1')).to be(100)
      end
    end

    describe 'delete' do
      it 'should delete a given uid' do
        expect(iuid.create('delete_test1', 'global')).not_to be_nil
        expect(iuid.get('delete_test1')).not_to be_nil
        expect(iuid.delete('delete_test1')).not_to be_nil
        expect(iuid.get('delete_test1')).to be_nil
      end
    end
  end

  describe 'concurrent access with YAML store' do
    require 'tmpdir'

    around(:each) do |example|
      Dir.mktmpdir('iuid-spec') do |dir|
        @yaml_file = File.join(dir, 'iuid_data.yaml')
        @cfg_file = File.join(dir, 'iuid.yaml')
        File.write(@cfg_file, YAML.dump(
          'adapter' => :YAML,
          'adapter_options' => { file: @yaml_file },
          'categories' => { 'webhosting' => 20_000, 'system' => 9_000 }
        ))
        example.run
      end
    end

    it 'allocates unique uids without collisions across threads sharing or creating instances' do
      shared = Iuid.new(@cfg_file)
      threads = 8.times.map do |t|
        Thread.new do
          instance = t.even? ? shared : Iuid.new(@cfg_file)
          10.times.map do |i|
            [
              instance.create("user_#{t}_#{i}", 'webhosting'),
              instance.create('shared_user', 'system')
            ]
          end
        end
      end

      results = threads.flat_map(&:value)
      per_user_uids = results.map(&:first)
      shared_uids = results.map(&:last)

      expect(per_user_uids.uniq.size).to eq(80)
      expect(per_user_uids.minmax).to eq([20_000, 20_079])
      expect(shared_uids.uniq).to eq([9_000])
    end

    if Process.respond_to?(:fork) && RUBY_ENGINE != 'jruby'
      it 'allocates unique uids without collisions across forked processes' do
        readers = 4.times.map do |p|
          r, w = IO.pipe
          pid = fork do
            r.close
            instance = Iuid.new(@cfg_file)
            allocated = 15.times.map do |i|
              [
                instance.create("proc_#{p}_#{i}", 'webhosting'),
                instance.create('cross_proc_shared', 'system')
              ]
            end
            w.write(Marshal.dump(allocated))
            w.close
            exit!(0)
          end
          w.close
          [pid, r]
        end

        results = readers.flat_map do |pid, r|
          data = Marshal.load(r.read)
          r.close
          Process.wait(pid)
          data
        end

        per_user_uids = results.map(&:first)
        shared_uids = results.map(&:last)

        expect(per_user_uids.uniq.size).to eq(60)
        expect(per_user_uids.minmax).to eq([20_000, 20_059])
        expect(shared_uids.uniq).to eq([9_000])
      end
    end
  end

  describe 'VERSION' do
    it 'should return a version' do
      expect(Iuid::VERSION::STRING).not_to be_empty
    end
  end
end
