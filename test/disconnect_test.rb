# frozen-string-literal: true

require_relative 'test_helper'

class DisconnectTest < AdapterTest
  def test_expired_streams_are_evicted_from_the_pool_and_reads_recover
    @db.get(1) # Warm Sequel’s SQLite version lookup before injecting the failing read.
    [
      'Hrana: The stream has expired due to inactivity',
      'Hrana: API error: STREAM_EXPIRED',
      'Hrana: API error: StreamExpired',
      'Hrana: Stream not found',
      'Hrana: Invalid baton',
      'Hrana: stream closed',
      'libSQL connection is closed'
    ].each do |message|
      connection = @db.synchronize{|conn| conn}
      native_error = Sequel::LibSQL::Native::Error.new(message)
      connection.stub(:query, proc{raise native_error}) do
        error = assert_raises(Sequel::DatabaseDisconnectError, message){@db.get(1)}
        assert_same native_error, error.wrapped_exception
      end
      assert_equal 0, @db.pool.size
      refute_same connection, @db.synchronize{|conn| conn}
      assert_equal 1, @db.get(1)
    end
  end

  def test_validation_reconnects_before_yielding_application_code
    @db.extension(:connection_validator)
    @db.pool.connection_validation_timeout = -1
    connection = @db.synchronize{|conn| conn}
    validations = 0
    connection.stub(:execute_batch, proc{|sql|
      assert_equal 'SELECT NULL', sql
      validations += 1
      raise Sequel::LibSQL::Native::Error, 'Hrana: STREAM_EXPIRED'
    }) do
      assert_equal 1, @db.get(1)
    end
    assert_equal 1, validations
    refute_same connection, @db.synchronize{|conn| conn}
  end

  def test_write_failures_are_not_replayed
    create_items
    connection = @db.synchronize{|conn| conn}
    attempts = 0
    connection.stub(:execute, proc{
      attempts += 1
      raise Sequel::LibSQL::Native::Error, 'Hrana: The stream has expired due to inactivity'
    }) do
      assert_raises(Sequel::DatabaseDisconnectError){@db[:items].insert(:name => 'once')}
    end
    assert_equal 1, attempts
    assert_equal 0, @db.pool.size
  end

  def test_transaction_body_is_not_replayed_on_disconnect
    create_items
    connection = @db.synchronize{|conn| conn}
    attempts = 0
    connection.stub(:execute, proc{raise Sequel::LibSQL::Native::Error, 'Hrana: Stream not found'}) do
      assert_raises(Sequel::DatabaseDisconnectError) do
        @db.transaction do
          attempts += 1
          @db[:items].insert(:name => 'once')
        end
      end
    end
    assert_equal 1, attempts
    assert_equal 0, @db.pool.size
  end

  def test_normal_sql_errors_do_not_evict_a_healthy_connection
    items = create_items
    items.insert(:name => 'one')
    connection = @db.synchronize{|conn| conn}
    assert_raises(Sequel::UniqueConstraintViolation){items.insert(:name => 'one')}
    assert_raises(Sequel::DatabaseError){@db.fetch('SELECT missing_column').all}
    assert_same connection, @db.synchronize{|conn| conn}
    assert_equal 1, items.count
  end
end
