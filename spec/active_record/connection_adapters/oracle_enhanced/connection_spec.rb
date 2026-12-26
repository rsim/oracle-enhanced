# frozen_string_literal: true

require "active_support/core_ext/object/with"

RSpec.describe "OracleEnhancedAdapter establish connection" do
  after(:each) do
    ActiveRecord::Base.connection_pool.disconnect!
  end

  it "should connect to database" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    expect(ActiveRecord::Base.lease_connection).not_to be_nil
    expect(ActiveRecord::Base.lease_connection.class).to eq(ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter)
  end

  it "should connect to database as SYSDBA" do
    ActiveRecord::Base.establish_connection(SYS_CONNECTION_PARAMS)
    expect(ActiveRecord::Base.lease_connection).not_to be_nil
    expect(ActiveRecord::Base.lease_connection.class).to eq(ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter)
  end

  it "should be active after connection to database" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    expect(ActiveRecord::Base.lease_connection.connect!).to be_active
  end

  it "should not be active after disconnection to database" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    ActiveRecord::Base.lease_connection.connect!.disconnect!
    expect(ActiveRecord::Base.lease_connection).not_to be_active
  end

  it "raises DatabaseConnectionError for an invalid username or password" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(password: "#{CONNECTION_PARAMS[:password]}_wrong"))
    expect { ActiveRecord::Base.lease_connection.connect! }
      .to raise_error(ActiveRecord::DatabaseConnectionError, /username\/password, username: #{CONNECTION_PARAMS[:username]}/)
  ensure
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
  end

  it "raises ConnectionNotEstablished when the database cannot be reached" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(port: 1))
    expect { ActiveRecord::Base.lease_connection.connect! }.to raise_error(ActiveRecord::ConnectionNotEstablished)
  ensure
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
  end

  it "should not be connected after disconnection and reconnect on the next query" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    conn = ActiveRecord::Base.lease_connection.connect!
    conn.disconnect!
    expect(conn).not_to be_connected
    expect(conn.select_value("SELECT 1 FROM dual")).to eq(1)
    expect(conn).to be_connected
  end

  it "should be active after reconnection to database" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    ActiveRecord::Base.lease_connection.reconnect!
    expect(ActiveRecord::Base.lease_connection).to be_active
  end

  it "should be active after reconnection to database with restore_transactions: true" do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    ActiveRecord::Base.lease_connection.reconnect!(restore_transactions: true)
    expect(ActiveRecord::Base.lease_connection).to be_active
  end

  describe "cursor_sharing" do
    # The test session uses CONNECTION_PARAMS (regular oracle_enhanced user,
    # no v$ access); SystemObserver is a separate AR connection on SYSTEM used
    # only to read v$parameter / v$ses_optimizer_env for assertions. Defined
    # via stub_const so the constant is scoped to each example and cleaned up
    # automatically by RSpec.
    before(:each) do
      stub_const("SystemObserver", Class.new(ActiveRecord::Base) { self.abstract_class = true })
      SystemObserver.establish_connection(SYSTEM_CONNECTION_PARAMS)
    end

    after(:each) { SystemObserver.remove_connection rescue nil }

    let(:server_default_cursor_sharing) do
      SystemObserver.connection.select_value(
        "select upper(value) from v$parameter where name = 'cursor_sharing'"
      )
    end

    # v$ses_optimizer_env returns the value lowercase; v$parameter returns it
    # uppercase. Normalize to uppercase so comparisons are stable across views.
    def session_cursor_sharing(connection)
      sid = connection.select_value("select sys_context('userenv', 'sid') from dual").to_i
      SystemObserver.connection.select_value(
        "select upper(value) from v$ses_optimizer_env where sid = #{sid} and name = 'cursor_sharing'"
      )
    end

    it "does not run ALTER SESSION when :cursor_sharing is unset" do
      expected = server_default_cursor_sharing
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq(expected)
    end

    it "does not run ALTER SESSION when :cursor_sharing is :default" do
      expected = server_default_cursor_sharing
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: :default))
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq(expected)
    end

    it "applies the explicit :cursor_sharing value when set to :force" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: :force))
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq("FORCE")
    end

    it "applies the explicit :cursor_sharing value when set to :exact" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: :exact))
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq("EXACT")
    end

    it "applies the explicit :cursor_sharing value when set to a String 'force'" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: "force"))
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq("FORCE")
    end

    it "applies the explicit :cursor_sharing value when set to a String 'exact'" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: "exact"))
      expect(session_cursor_sharing(ActiveRecord::Base.lease_connection)).to eq("EXACT")
    end

    it "raises ArgumentError for an unsupported cursor_sharing value" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(cursor_sharing: "not_a_valid_mode"))
      expect { ActiveRecord::Base.lease_connection }.to raise_error(ArgumentError, /Invalid :cursor_sharing value/)
    end

    it "validates cursor_sharing before connecting" do
      config = CONNECTION_PARAMS.merge(cursor_sharing: "not_a_valid_mode", password: "#{CONNECTION_PARAMS[:password]}_wrong")
      expect { ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(config) }.to raise_error(ArgumentError, /Invalid :cursor_sharing value/)
    end
  end

  it "should not use JDBC statement caching" do
    if ORACLE_ENHANCED_CONNECTION == :jdbc
      ActiveRecord::Base.establish_connection(SYSTEM_CONNECTION_PARAMS)
      expect(ActiveRecord::Base.lease_connection.raw_connection.getImplicitCachingEnabled).to be(false)
      expect(ActiveRecord::Base.lease_connection.raw_connection.getStatementCacheSize).to eq(-1)
    end
  end

  it "should use JDBC statement caching" do
    if ORACLE_ENHANCED_CONNECTION == :jdbc
      ActiveRecord::Base.establish_connection(SYSTEM_CONNECTION_PARAMS.merge(jdbc_statement_cache_size: 100))
      expect(ActiveRecord::Base.lease_connection.raw_connection.getImplicitCachingEnabled).to be(true)
      expect(ActiveRecord::Base.lease_connection.raw_connection.getStatementCacheSize).to eq(100)
      # else: don't raise error if OCI connection has parameter "jdbc_statement_cache_size", still ignore it
    end
  end

  it "should not encrypt JDBC network connection" do
    skip "Oracle 11g XE does not support native network encryption" if ENV["DATABASE_VERSION"] == "11.2.0.2"
    if ORACLE_ENHANCED_CONNECTION == :jdbc
      ActiveRecord::Base.establish_connection(SYSTEM_CONNECTION_PARAMS.merge(jdbc_connect_properties: { "oracle.net.encryption_client" => "REJECTED" }))
      expect(ActiveRecord::Base.lease_connection.select_all("SELECT COUNT(*) Records FROM v$Session_Connect_Info WHERE SID=SYS_CONTEXT('USERENV', 'SID') AND Network_Service_Banner LIKE '%Encryption service adapter%'").to_a).to eq([{ "records" => 0 }])
    end
  end

  it "should encrypt JDBC network connection" do
    skip "Oracle 11g XE does not support native network encryption" if ENV["DATABASE_VERSION"] == "11.2.0.2"
    if ORACLE_ENHANCED_CONNECTION == :jdbc
      ActiveRecord::Base.establish_connection(SYSTEM_CONNECTION_PARAMS.merge(jdbc_connect_properties: { "oracle.net.encryption_client" => "REQUESTED" }))
      expect(ActiveRecord::Base.lease_connection.select_all("SELECT COUNT(*) Records FROM v$Session_Connect_Info WHERE SID=SYS_CONTEXT('USERENV', 'SID') AND Network_Service_Banner LIKE '%Encryption service adapter%'").to_a).to eq([{ "records" => 1 }])
    end
  end

  it "should connect to database using service_name" do
    ActiveRecord::ConnectionAdapters::OracleEnhanced.deprecator.silence do
      ActiveRecord::Base.establish_connection(SERVICE_NAME_CONNECTION_PARAMS)
      expect(ActiveRecord::Base.lease_connection).not_to be_nil
      expect(ActiveRecord::Base.lease_connection.class).to eq(ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter)
    end
  end
end

RSpec.describe "OracleEnhancedConnection" do
  describe "create connection" do
    before(:all) do
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)
    end

    before(:each) do
      @conn.ping
    rescue ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)
    end

    it "should create new connection" do
      expect(@conn.ping).to be(true)
    end

    it "should ping active connection" do
      expect(@conn.ping).to be_truthy
    end

    it "should not ping inactive connection" do
      @conn.logoff
      expect { @conn.ping }.to raise_error(ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException)
    end

    it "warns that #active? is deprecated" do
      expect {
        expect(@conn.active?).to be(true)
      }.to output(/Connection#active\? is deprecated/).to_stderr
    end

    it "warns that #active is deprecated" do
      expect {
        expect(@conn.active).to be(true)
      }.to output(/Connection#active is deprecated/).to_stderr
    end

    it "warns that #active= is deprecated" do
      expect {
        @conn.active = true
      }.to output(/Connection#active= is deprecated/).to_stderr
    end

    it "should reset active connection" do
      @conn.reset!
      expect(@conn.ping).to be(true)
    end

    it "should be in autocommit mode after connection" do
      expect(@conn).to be_autocommit
    end

    it "should raise ArgumentError when JDBC exec is called with bindvars" do
      skip unless ORACLE_ENHANCED_CONNECTION == :jdbc
      expect {
        ActiveRecord::ConnectionAdapters::OracleEnhanced.deprecator.silence { @conn.exec("SELECT ? FROM dual", 1) }
      }.to raise_error(ArgumentError, /JDBC exec does not support bindvars/)
    end
  end

  describe "deprecated Oracle JDBC drivers" do
    let(:connection_class) { ActiveRecord::ConnectionAdapters::OracleEnhanced::JDBCConnection }

    before do
      skip unless ORACLE_ENHANCED_CONNECTION == :jdbc
      connection_class.instance_variable_set(:@driver_version_checked, nil)
    end

    after do
      connection_class.instance_variable_set(:@driver_version_checked, nil) if ORACLE_ENHANCED_CONNECTION == :jdbc
    end

    it "warns once when the driver is older than 12.2 (ojdbc6.jar or ojdbc7.jar)" do
      driver = double("OracleDriver", getMajorVersion: 12, getMinorVersion: 1)
      expect {
        connection_class.warn_if_driver_deprecated(driver)
      }.to output(/Oracle JDBC driver 12\.1 \(ojdbc6\.jar or ojdbc7\.jar\) is deprecated/).to_stderr
      expect { connection_class.warn_if_driver_deprecated(driver) }.not_to output.to_stderr
    end

    it "does not warn for a 12.2 driver" do
      driver = double("OracleDriver", getMajorVersion: 12, getMinorVersion: 2)
      expect { connection_class.warn_if_driver_deprecated(driver) }.not_to output.to_stderr
    end

    it "does not warn for a 19c or later driver" do
      driver = double("OracleDriver", getMajorVersion: 19, getMinorVersion: 25)
      expect { connection_class.warn_if_driver_deprecated(driver) }.not_to output.to_stderr
    end
  end

  describe "create connection with schema option" do
    before(:each) do
      ActiveRecord::Base.establish_connection(CONNECTION_WITH_SCHEMA_PARAMS)
    end

    after(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    it "should create new connection" do
      expect(ActiveRecord::Base.lease_connection.connect!).to be_active
    end

    it "should switch to specified schema" do
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(CONNECTION_WITH_SCHEMA_PARAMS[:schema].upcase)
      expect(ActiveRecord::Base.lease_connection.current_user).to eq(CONNECTION_WITH_SCHEMA_PARAMS[:username].upcase)
    end

    it "should switch to specified schema after reset" do
      ActiveRecord::Base.lease_connection.reset!
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(CONNECTION_WITH_SCHEMA_PARAMS[:schema].upcase)
    end

    it "connects and switches to specified schema on reset! when not connected yet" do
      connection = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(CONNECTION_WITH_SCHEMA_PARAMS)
      connection.reset!
      expect(connection).to be_connected
      expect(connection.current_schema).to eq(CONNECTION_WITH_SCHEMA_PARAMS[:schema].upcase)
    ensure
      connection&.disconnect!
    end

    it "should raise ArgumentError for a :schema value that is not an Oracle unquoted identifier" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(schema: "oracle_enhanced;DROP TABLE x;--"))
      expect { ActiveRecord::Base.lease_connection }.to raise_error(ArgumentError, /Invalid :schema value/)
    end

    it "validates :schema before connecting" do
      config = CONNECTION_PARAMS.merge(schema: "oracle_enhanced;DROP TABLE x;--", password: "#{CONNECTION_PARAMS[:password]}_wrong")
      expect { ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(config) }.to raise_error(ArgumentError, /Invalid :schema value/)
    end

    it "honors :schema passed via DATABASE_URL query string" do
      url = "oracle-enhanced://#{DATABASE_USER}:#{DATABASE_PASSWORD}@#{DATABASE_HOST}:#{DATABASE_PORT}/#{DATABASE_NAME}?schema=#{DATABASE_SCHEMA}"
      ActiveRecord::Base.establish_connection(url)
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(DATABASE_SCHEMA.upcase)
      expect(ActiveRecord::Base.lease_connection.current_user).to eq(DATABASE_USER.upcase)
    end
  end

  describe ":service_name option (alias for :database)" do
    after(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    it "connects when :service_name is supplied in place of :database" do
      config = CONNECTION_PARAMS.dup
      service_name = config.delete(:database)
      config[:service_name] = service_name
      ActiveRecord::Base.establish_connection(config)
      expect(ActiveRecord::Base.lease_connection.connect!).to be_active
    end

    it "honors :service_name passed via DATABASE_URL query string" do
      url = "oracle-enhanced://#{DATABASE_USER}:#{DATABASE_PASSWORD}@#{DATABASE_HOST}:#{DATABASE_PORT}/?service_name=#{DATABASE_NAME}"
      ActiveRecord::Base.establish_connection(url)
      expect(ActiveRecord::Base.lease_connection.connect!).to be_active
    end

    it "raises ArgumentError when both :service_name and :database are set" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(service_name: DATABASE_NAME))
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Cannot specify more than one of :database, :service_name/)
    end

    it "raises ArgumentError when :service_name starts with '/'" do
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:service_name] = "/#{DATABASE_NAME}"
      ActiveRecord::Base.establish_connection(config)
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, %r{Invalid :service_name value .*; must not start with '/'})
    end
  end

  describe ":sid option" do
    after(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    # Live SID connection — only runs against Oracle 11g XE in the
    # `test_11g` CI workflow, where DATABASE_NAME=XE happens to refer to
    # both the SID and the registered service name. Modern PDB-based
    # deployments cannot be reached by SID, so the test is skipped there.
    it "connects when :sid is supplied" do
      skip "SID-based connection requires a SID-registered instance (Oracle 11g XE)" unless DATABASE_NAME.casecmp?("XE")
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:sid] = DATABASE_NAME
      ActiveRecord::Base.establish_connection(config)
      expect(ActiveRecord::Base.lease_connection.connect!).to be_active
    end

    it "honors :sid passed via DATABASE_URL query string" do
      skip "SID-based connection requires a SID-registered instance (Oracle 11g XE)" unless DATABASE_NAME.casecmp?("XE")
      url = "oracle-enhanced://#{DATABASE_USER}:#{DATABASE_PASSWORD}@#{DATABASE_HOST}:#{DATABASE_PORT}/?sid=#{DATABASE_NAME}"
      ActiveRecord::Base.establish_connection(url)
      expect(ActiveRecord::Base.lease_connection.connect!).to be_active
    end

    it "raises ArgumentError when both :sid and :database are set" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(sid: DATABASE_NAME))
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Cannot specify more than one of :database, :sid/)
    end

    it "raises ArgumentError when both :sid and :service_name are set" do
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:service_name] = DATABASE_NAME
      config[:sid] = DATABASE_NAME
      ActiveRecord::Base.establish_connection(config)
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Cannot specify more than one of :service_name, :sid/)
    end

    it "raises ArgumentError when all three of :database, :service_name and :sid are set" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(service_name: DATABASE_NAME, sid: DATABASE_NAME))
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Cannot specify more than one of :database, :service_name, :sid/)
    end

    it "raises ArgumentError when :sid starts with '/'" do
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:sid] = "/#{DATABASE_NAME}"
      ActiveRecord::Base.establish_connection(config)
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Invalid :sid value/)
    end

    it "raises ArgumentError when :sid starts with ':'" do
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:sid] = ":#{DATABASE_NAME}"
      ActiveRecord::Base.establish_connection(config)
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Invalid :sid value/)
    end

    it "raises ArgumentError when :sid contains a TNS connect descriptor" do
      config = CONNECTION_PARAMS.dup
      config.delete(:database)
      config[:sid] = "(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST=foo)(PORT=1521))(CONNECT_DATA=(SID=XE)))"
      ActiveRecord::Base.establish_connection(config)
      expect { ActiveRecord::Base.lease_connection }
        .to raise_error(ArgumentError, /Invalid :sid value/)
    end
  end

  describe "`:database` value with leading `/`" do
    after(:each) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    it "still connects (behaviour unchanged)" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(database: "/#{DATABASE_NAME}"))
      ActiveRecord::ConnectionAdapters::OracleEnhanced.deprecator.silence do
        expect(ActiveRecord::Base.lease_connection.connect!).to be_active
      end
    end

    it "emits an OracleEnhanced.deprecator warning naming the recommended replacements" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(database: "/#{DATABASE_NAME}"))
      expect {
        ActiveRecord::Base.lease_connection
      }.to output(
        %r{DEPRECATION WARNING: Setting `:database`.*starts with `/`.*database: "#{DATABASE_NAME}".*service_name: "#{DATABASE_NAME}"}mo
      ).to_stderr
    end

    it "points the 'called from' frame at the user's call site, not adapter internals" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(database: "/#{DATABASE_NAME}"))
      expect {
        ActiveRecord::Base.lease_connection
      }.to output(%r{called from .*\bconnection_spec\.rb:\d+}).to_stderr
    end

    it "does not warn when :database has no leading slash" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      expect {
        ActiveRecord::Base.lease_connection
      }.not_to output(/value that starts with `\//).to_stderr
    end
  end

  describe "`:database` value with leading `:`" do
    after(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    it "raises ArgumentError pointing at the :sid option" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(database: ":#{DATABASE_NAME}"))
      expect {
        ActiveRecord::Base.lease_connection
      }.to raise_error(ArgumentError, /Setting `:database` to a value that starts with `:`.*`:sid` option/m)
    end
  end

  describe "resolving unqualified names with :schema set to a different user" do
    # Pins down the end-to-end contract of the `:schema` connection option:
    #
    # When `:schema` is present in the connection config, two independent
    # mechanisms must line up so that unqualified references to tables owned
    # by the `:schema` user resolve correctly end-to-end:
    #
    #   1. At connect time, the adapter runs
    #      `ALTER SESSION SET CURRENT_SCHEMA = <schema>`, so Oracle's own name
    #      resolution treats unqualified identifiers in SQL as belonging to
    #      the `:schema` user.
    #   2. The connection wrapper sets `@owner = config[:schema]` (falling
    #      back to `config[:username]`), so the adapter's catalog-lookup path
    #      (`data_source_exists?`, `column_definitions`, `indexes`, etc.)
    #      defaults its owner filter to the `:schema` user.
    #
    # If either mechanism drifts — e.g. someone changes `@owner` to track the
    # login user instead of `:schema`, or drops the ALTER SESSION at connect
    # time — the matching assertion below will fail, forcing the change to be
    # a conscious decision rather than a silent behavior drift.
    schema_owner_params = CONNECTION_PARAMS.merge(username: DATABASE_SCHEMA, password: DATABASE_SCHEMA)

    before(:all) do
      @schema_conn = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(schema_owner_params)
      @schema_conn.drop_table :schema_probe_table, if_exists: true
      @schema_conn.create_table :schema_probe_table, id: :integer
      @schema_conn.execute "GRANT SELECT ON schema_probe_table TO #{DATABASE_USER}"

      ActiveRecord::Base.establish_connection(CONNECTION_WITH_SCHEMA_PARAMS)
    end

    after(:all) do
      ActiveRecord::Base.remove_connection
      @schema_conn.drop_table :schema_probe_table, if_exists: true
      @schema_conn.disconnect!
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    it "sets CURRENT_SCHEMA so unqualified raw SQL resolves in the :schema user" do
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(DATABASE_SCHEMA.upcase)
      expect {
        ActiveRecord::Base.lease_connection.execute("SELECT COUNT(*) FROM schema_probe_table")
      }.not_to raise_error
    end

    it "data_source_exists? resolves an unqualified name in the :schema user" do
      expect(ActiveRecord::Base.lease_connection.data_source_exists?("schema_probe_table")).to be true
    end
  end

  describe "create connection with NLS parameters" do
    after do
      ENV["NLS_TERRITORY"] = nil
    end

    it "should use NLS_TERRITORY environment variable" do
      ENV["NLS_TERRITORY"] = "JAPAN"
      conn = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(CONNECTION_PARAMS)
      expect(conn.select_value("select SYS_CONTEXT('userenv', 'NLS_TERRITORY') from dual")).to eq("JAPAN")
    ensure
      conn&.disconnect!
    end

    it "should use configuration value and ignore NLS_TERRITORY environment variable" do
      ENV["NLS_TERRITORY"] = "AMERICA"
      conn = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(CONNECTION_PARAMS.merge(nls_territory: "INDONESIA"))
      expect(conn.select_value("select SYS_CONTEXT('userenv', 'NLS_TERRITORY') from dual")).to eq("INDONESIA")
    ensure
      conn&.disconnect!
    end
  end

  describe "Fixed NLS parameters" do
    after do
      ENV["NLS_DATE_FORMAT"] = nil
    end

    it "should ignore NLS_DATE_FORMAT environment variable" do
      ENV["NLS_DATE_FORMAT"] = "YYYY-MM-DD"
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      expect(ActiveRecord::Base.lease_connection.select_value("select SYS_CONTEXT('userenv', 'NLS_DATE_FORMAT') from dual")).to eq("YYYY-MM-DD HH24:MI:SS")
    end

    it "should ignore NLS_DATE_FORMAT configuration value" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS.merge(nls_date_format: "YYYY-MM-DD HH24:MI"))
      expect(ActiveRecord::Base.lease_connection.select_value("select SYS_CONTEXT('userenv', 'NLS_DATE_FORMAT') from dual")).to eq("YYYY-MM-DD HH24:MI:SS")
    end

    it "should use default value when NLS_DATE_FORMAT environment variable is not set" do
      ENV["NLS_DATE_FORMAT"] = nil
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      default = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter::FIXED_NLS_PARAMETERS[:nls_date_format]
      expect(ActiveRecord::Base.lease_connection.select_value("select SYS_CONTEXT('userenv', 'NLS_DATE_FORMAT') from dual")).to eq(default)
    end
  end

  describe "session settings survive reconnect!" do
    it "re-applies FIXED_NLS_PARAMETERS after reconnect!" do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      expected = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter::FIXED_NLS_PARAMETERS[:nls_date_format]
      # Taint NLS_DATE_FORMAT on the current session so the post-reconnect
      # assertion can only pass if configure_connection actively re-applies
      # FIXED_NLS_PARAMETERS on the fresh physical session.
      ActiveRecord::Base.lease_connection.execute("ALTER SESSION SET NLS_DATE_FORMAT = 'DD-MON-RRRR'")
      ActiveRecord::Base.lease_connection.reconnect!
      expect(ActiveRecord::Base.lease_connection.select_value("select SYS_CONTEXT('userenv', 'NLS_DATE_FORMAT') from dual")).to eq(expected)
    end

    it "re-applies current_schema after reconnect!" do
      ActiveRecord::Base.establish_connection(CONNECTION_WITH_SCHEMA_PARAMS)
      expected = CONNECTION_WITH_SCHEMA_PARAMS[:schema].upcase
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(expected)
      ActiveRecord::Base.lease_connection.reconnect!
      expect(ActiveRecord::Base.lease_connection.current_schema).to eq(expected)
    end

    it "re-applies cursor_sharing after reconnect!" do
      ActiveRecord::Base.establish_connection(SYSTEM_CONNECTION_PARAMS.merge(cursor_sharing: :exact))
      expect(ActiveRecord::Base.lease_connection.select_value("select value from v$parameter where name = 'cursor_sharing'")).to eq("EXACT")
      ActiveRecord::Base.lease_connection.reconnect!
      expect(ActiveRecord::Base.lease_connection.select_value("select value from v$parameter where name = 'cursor_sharing'")).to eq("EXACT")
    end
  end

  if defined?(OCI8)
    describe "with TCP keepalive parameters" do
      it "should use database default `tcp_keepalive` value true by default" do
        ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)

        expect(OCI8.properties[:tcp_keepalive]).to be true
      end

      it "should use modified `tcp_keepalive` value false" do
        ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS.dup.merge(tcp_keepalive: false))

        expect(OCI8.properties[:tcp_keepalive]).to be false
      end

      it "should use database default `tcp_keepalive_time` value 600 by default" do
        ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)

        expect(OCI8.properties[:tcp_keepalive_time]).to eq(600)
      end

      it "should use modified `tcp_keepalive_time` value 3000" do
        ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS.dup.merge(tcp_keepalive_time: 3000))

        expect(OCI8.properties[:tcp_keepalive_time]).to eq(3000)
      end
    end
  end

  describe "with non-string parameters" do
    before(:all) do
      params = CONNECTION_PARAMS.dup
      params[:username] = params[:username].to_sym
      params[:password] = params[:password].to_sym
      params[:database] = params[:database].to_sym
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
    end

    it "should create new connection" do
      expect(@conn.ping).to be(true)
    end
  end

  describe "with slash-prefixed database name (service name)" do
    before(:all) do
      params = CONNECTION_PARAMS.dup
      params[:database] = "/#{params[:database]}" unless params[:database].start_with?("/")
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
    end

    it "should create new connection" do
      expect(@conn.ping).to be(true)
    end
  end

  describe "default_timezone" do
    include SchemaSpecHelper

    before(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_WITH_TIMEZONE_PARAMS)
      schema_define do
        create_table :posts, force: true do |t|
          t.timestamps null: false
        end
      end
      class ::Post < ActiveRecord::Base
      end
    end

    after(:all) do
      Object.send(:remove_const, "Post") if defined?(Post)
      ActiveRecord::Base.clear_cache!
    end

    it "should respect default_timezone = :utc than time_zone setting" do
      # it expects that ActiveRecord.default_timezone = :utc
      ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_WITH_TIMEZONE_PARAMS)
      post = Post.create!
      created_at = post.created_at
      expect(post).to eq(Post.find_by!(created_at: created_at))
    end
  end

  describe "DATE and TIMESTAMP values at the limits of the Oracle range" do
    after(:each) do
      ActiveRecord::Base.remove_connection
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    end

    # Not 0001-01-01 00:00:00: ruby-oci8 fetches DATE as TIMESTAMP WITH TIME ZONE in the session
    # time zone, and for a zone east of UTC Oracle reports the UTC year of that value, -1.
    {
      "TO_DATE('0001-01-02 00:00:00', 'YYYY-MM-DD HH24:MI:SS')" => [1, 1, 2, 0, 0, 0, 0],
      "TO_DATE('9999-12-31 23:59:59', 'YYYY-MM-DD HH24:MI:SS')" => [9999, 12, 31, 23, 59, 59, 0],
      "TO_TIMESTAMP('9999-12-31 23:59:59.999999', 'YYYY-MM-DD HH24:MI:SS.FF6')" => [9999, 12, 31, 23, 59, 59, 999999],
    }.each do |expression, expected|
      [:utc, :local].each do |timezone|
        it "returns #{expression} as a Time with default_timezone = :#{timezone}" do
          # The session time zone is set when connecting, so connect under the tested default_timezone.
          value = ActiveRecord.with(default_timezone: timezone) do
            ActiveRecord::Base.remove_connection
            ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
            ActiveRecord::Base.lease_connection.select_value("SELECT #{expression} FROM dual")
          end
          expect(value).to be_a(Time)
          expect(value.utc?).to eq(timezone == :utc)
          expect([value.year, value.month, value.day, value.hour, value.min, value.sec, value.usec]).to eq(expected)
        end
      end
    end
  end

  describe 'with host="connection-string"' do
    let(:username) { CONNECTION_PARAMS[:username] }
    let(:password) { CONNECTION_PARAMS[:password] }
    let(:connection_string) { "(DESCRIPTION=(ADDRESS_LIST=(ADDRESS=(PROTOCOL=tcp)(HOST=#{DATABASE_HOST})(PORT=#{DATABASE_PORT})))(CONNECT_DATA=(SERVICE_NAME=#{DATABASE_NAME})))" }
    let(:params) { { username: username, password: password, host: "connection-string", database: connection_string } }

    it "uses the database param as the connection string" do
      if ORACLE_ENHANCED_CONNECTION == :jdbc
        expect(java.sql.DriverManager).to receive(:getConnection).with("jdbc:oracle:thin:@#{connection_string}", anything).and_call_original
      else
        expect(OCI8).to receive(:new).with(username, password, connection_string, nil).and_call_original
      end
      conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
      expect(conn.ping).to be(true)
    end
  end

  if defined?(RUBY_ENGINE) && RUBY_ENGINE == "jruby"

    describe "create JDBC connection" do
      it "should create new connection using :url" do
        params = CONNECTION_PARAMS.dup
        params[:url] = "jdbc:oracle:thin:@#{DATABASE_HOST && "//#{DATABASE_HOST}#{DATABASE_PORT && ":#{DATABASE_PORT}"}/"}#{DATABASE_NAME}"

        params[:host] = nil
        params[:database] = nil
        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
        expect(@conn.ping).to be(true)
      end

      it "should create new connection using :url and tnsnames alias" do
        params = CONNECTION_PARAMS.dup
        params[:url] = "jdbc:oracle:thin:@#{DATABASE_NAME}"
        params[:host] = nil
        params[:database] = nil
        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
        expect(@conn.ping).to be(true)
      end

      it "should create new connection using just tnsnames alias" do
        params = CONNECTION_PARAMS.dup
        params[:host] = nil
        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
        expect(@conn.ping).to be(true)
      end

      it "should create a new connection using JNDI" do
        begin
          import "oracle.jdbc.driver.OracleDriver"
          import "org.apache.commons.pool.impl.GenericObjectPool"
          import "org.apache.commons.dbcp.PoolingDataSource"
          import "org.apache.commons.dbcp.PoolableConnectionFactory"
          import "org.apache.commons.dbcp.DriverManagerConnectionFactory"
        rescue NameError => e
          return skip e.message
        end

        class InitialContextMock
          def initialize
            connection_pool = GenericObjectPool.new(nil)
            uri = "jdbc:oracle:thin:@#{DATABASE_HOST && "#{DATABASE_HOST}:"}#{DATABASE_PORT && "#{DATABASE_PORT}:"}#{DATABASE_NAME}"
            connection_factory = DriverManagerConnectionFactory.new(uri, DATABASE_USER, DATABASE_PASSWORD)
            PoolableConnectionFactory.new(connection_factory, connection_pool, nil, nil, false, true)
            @data_source = PoolingDataSource.new(connection_pool)
            @data_source.access_to_underlying_connection_allowed = true
          end
          def lookup(path)
            if path == "java:/comp/env"
              self
            else
              @data_source
            end
          end
        end

        allow(javax.naming.InitialContext).to receive(:new).and_return(InitialContextMock.new)

        params = {}
        params[:jndi] = "java:comp/env/jdbc/test"
        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
        expect(@conn.ping).to be(true)
      end

      def jndi_wrapper_for(oracle_connection, &is_wrapper_for)
        handler = Class.new do
          include java.lang.reflect.InvocationHandler

          def initialize(target, is_wrapper_for)
            @target = target
            @is_wrapper_for = is_wrapper_for
          end

          def invoke(_proxy, method, args)
            return @is_wrapper_for.call if @is_wrapper_for && method.name == "isWrapperFor"
            method.invoke(@target, *args.to_a)
          end
        end
        # a JDK dynamic proxy that implements only java.sql.Connection
        java.lang.reflect.Proxy.newProxyInstance(
          JRuby.runtime.jruby_class_loader, [java.sql.Connection.java_class].to_java(java.lang.Class), handler.new(oracle_connection, is_wrapper_for)
        )
      end

      def stub_jndi_data_source(connection)
        data_source = double("DataSource", connection: connection)
        context = double("InitialContext")
        allow(context).to receive(:lookup).with("java:/comp/env").and_return(context)
        allow(context).to receive(:lookup).with("java:comp/env/jdbc/test").and_return(data_source)
        allow(javax.naming.InitialContext).to receive(:new).and_return(context)
      end

      it "should unwrap the Oracle connection from a JNDI connection wrapper" do
        oracle_connection = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS).raw_connection
        stub_jndi_data_source(jndi_wrapper_for(oracle_connection))

        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(jndi: "java:comp/env/jdbc/test")
        expect(@conn.raw_connection).to be_a(Java::OracleJdbc::OracleConnection)
        expect(@conn.ping).to be(true)
        expect {
          Java::OracleSql::CLOB.createTemporary(@conn.raw_connection, false, Java::OracleSql::CLOB::DURATION_SESSION)
        }.not_to raise_error
        @conn.logoff
        expect(oracle_connection.isClosed).to be(true)
      ensure
        oracle_connection&.close unless oracle_connection&.isClosed
      end

      it "should keep a JNDI connection wrapper that fails to answer isWrapperFor" do
        oracle_connection = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS).raw_connection
        wrapper = jndi_wrapper_for(oracle_connection) { raise java.sql.SQLException.new("not supported") }
        stub_jndi_data_source(wrapper)

        @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(jndi: "java:comp/env/jdbc/test")
        expect(@conn.raw_connection).to equal(wrapper)
        expect(@conn.ping).to be(true)
      ensure
        @conn&.logoff
        oracle_connection&.close unless oracle_connection&.isClosed
      end
    end

    it "should fall back to directly instantiating OracleDriver" do
      params = CONNECTION_PARAMS.dup
      params[:url] = "jdbc:oracle:thin:@#{DATABASE_HOST && "//#{DATABASE_HOST}#{DATABASE_PORT && ":#{DATABASE_PORT}"}/"}#{DATABASE_NAME}"
      params[:host] = nil
      params[:database] = nil
      allow(java.sql.DriverManager).to receive(:getConnection).and_raise("no suitable driver found")
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(params)
      expect(@conn.ping).to be(true)
    end

  end

  describe "SQL execution" do
    before(:all) do
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)
    end

    it "warns that #exec is deprecated" do
      expect {
        expect(@conn.exec("SELECT * FROM dual")).not_to be_nil
      }.to output(/Connection#exec is deprecated/).to_stderr
    end

    it "warns that #select is deprecated" do
      expect {
        expect(@conn.select("SELECT * FROM dual")).to eq([{ "dummy" => "X" }])
      }.to output(/Connection#select is deprecated/).to_stderr
    end

    it "warns that #select is deprecated when also returning columns" do
      expect {
        expect(@conn.select("SELECT * FROM dual", nil, true)).to eq([ [{ "dummy" => "X" }], ["dummy"] ])
      }.to output(/Connection#select is deprecated/).to_stderr
    end

    it "warns that #select_no_retry is deprecated" do
      skip unless ORACLE_ENHANCED_CONNECTION == :jdbc
      expect {
        expect(@conn.select_no_retry("SELECT * FROM dual")).to eq([{ "dummy" => "X" }])
      }.to output(/JDBCConnection#select_no_retry is deprecated/).to_stderr
    end

    it "warns that #exec_no_retry is deprecated" do
      skip unless ORACLE_ENHANCED_CONNECTION == :jdbc
      expect {
        expect(@conn.exec_no_retry("SELECT * FROM dual")).to be(true)
      }.to output(/JDBCConnection#exec_no_retry is deprecated/).to_stderr
    end
  end

  describe "SQL with bind parameters" do
    before(:all) do
      @conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(CONNECTION_PARAMS)
    end

    it "should execute SQL statement with bind parameter" do
      cursor = @conn.prepare("SELECT * FROM dual WHERE :1 = 1")
      cursor.bind_param(1, 1)
      cursor.exec
      expect(cursor.get_col_names).to eq(["DUMMY"])
      expect(cursor.fetch).to eq(["X"])
      cursor.close
    end

    it "should execute prepared statement with different bind parameters" do
      cursor = @conn.prepare("SELECT * FROM dual WHERE :1 = 1")
      cursor.bind_param(1, 1)
      cursor.exec
      expect(cursor.fetch).to eq(["X"])
      cursor.bind_param(1, 0)
      cursor.exec
      expect(cursor.fetch).to be_nil
      cursor.close
    end
  end

  describe "SQL with bind parameters when NLS_NUMERIC_CHARACTERS is set to ', '" do
    before(:all) do
      ENV["NLS_NUMERIC_CHARACTERS"] = ", "
      @conn_base = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.new(CONNECTION_PARAMS)
      @conn = @conn_base.send(:valid_raw_connection)
      @conn_base.execute "CREATE TABLE test_employees (age NUMBER(10,2))"
    end

    after(:all) do
      ENV["NLS_NUMERIC_CHARACTERS"] = nil
      @conn_base&.drop_table("test_employees", if_exists: true)
      @conn_base&.disconnect!
      ActiveRecord::Base.clear_cache!
    end

    it "should execute prepared statement with decimal bind parameter" do
      cursor = @conn.prepare("INSERT INTO test_employees VALUES(:1)")
      type_metadata = ActiveRecord::ConnectionAdapters::SqlTypeMetadata.new(sql_type: "NUMBER", type: :decimal, limit: 10, precision: nil, scale: 2)
      cast_type = @conn_base.lookup_cast_type("NUMBER(10,2)")
      column = ActiveRecord::ConnectionAdapters::OracleEnhanced::Column.new("age", cast_type, nil, type_metadata, false, comment: nil)
      expect(column.type).to eq(:decimal)
      # Here 1.5 expects that this value has been type casted already
      # it should use bind_params in the long term.
      cursor.bind_param(1, 1.5)
      cursor.exec
      cursor.close
      cursor = @conn.prepare("SELECT age FROM test_employees")
      cursor.exec
      expect(cursor.fetch).to eq([1.5])
      cursor.close
    end
  end

  describe "auto reconnection" do
    include SchemaSpecHelper

    before(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      @conn = ActiveRecord::Base.lease_connection.send(:valid_raw_connection)
      @sys_conn = ActiveRecord::ConnectionAdapters::OracleEnhanced::Connection.create(SYS_CONNECTION_PARAMS)
      schema_define do
        create_table :posts, force: true
      end
      class ::Post < ActiveRecord::Base
      end
    end

    after(:all) do
      Object.send(:remove_const, "Post")
      ActiveRecord::Base.clear_cache!
    end

    before(:each) do
      # Always reconnect so that prepared statement / cursor caches do
      # not carry stale OCI8::Cursor objects from a previous example
      # whose `kill_current_session` invalidated them. Checking
      # `@conn.active?` only reconnects the raw OCI handle; the
      # AR-level prepared statement cache can still hold a closed
      # cursor that the next `Post.create!` will try to bind_param on.
      ActiveRecord::Base.lease_connection.reconnect!
    end

    # Runs +sql+ on a driver-level connection and returns the first column
    # of the first row. The SYS lookups cannot go through the AR adapter
    # because it connects as the application user.
    def select_value_from(conn, sql)
      cursor = conn.prepare(sql)
      cursor.exec
      cursor.fetch&.first
    ensure
      cursor&.close
    end

    def execute_on(conn, sql)
      cursor = conn.prepare(sql)
      cursor.exec
    ensure
      cursor&.close
    end

    def kill_current_session
      execute_on(@sys_conn, "ALTER SYSTEM KILL SESSION '#{connection_id_from_server(@conn)}' IMMEDIATE")
    end

    def connection_id_from_server(conn)
      audsid = select_value_from(conn, "SELECT TO_CHAR(userenv('sessionid')) FROM dual")
      select_value_from(@sys_conn, "SELECT s.sid||','||s.serial# sid_serial
          FROM   v$session s
          WHERE  audsid = '#{audsid}'")
    end

    # Regression test ported from rails/rails#46273, which only covers
    # Mysql2 and PostgreSQL in the Rails repository.
    it "adapter #execute is retryable when allow_retry: true is passed" do
      initial_connection_id = connection_id_from_server(@conn)
      kill_current_session
      expect { ActiveRecord::Base.lease_connection.execute("SELECT 1 FROM dual", allow_retry: true) }.not_to raise_error
      expect(connection_id_from_server(@conn)).not_to eq(initial_connection_id)
    end

    # Arel-built SELECTs route through `with_raw_connection(allow_retry: true)`
    # in `database_statements.rb` and the collector keeps `retryable` true on
    # both the row limiting clause (FETCH FIRST) and the ROWNUM forms, so a session
    # kill is transparently recovered at the AR layer.
    it "recovers a killed-session SELECT via AR retry" do
      Post.create!
      kill_current_session
      expect(Post.take).not_to be_nil
    end

    # Direct `select_all` call exercises the same `perform_query` →
    # `with_raw_connection(allow_retry: true)` path the Arel-built SELECTs
    # rely on, without going through Arel / record materialisation.
    it "adapter #select_all recovers a killed-session SELECT via AR retry" do
      kill_current_session
      expect(ActiveRecord::Base.lease_connection.select_all("SELECT * FROM dual", allow_retry: true).to_a).to eq([{ "dummy" => "X" }])
    end

    # Inverse of the rails/rails#46273 port above: `execute` defaults to
    # `allow_retry: false`, which is the right semantics for DDL/DML that
    # cannot be safely re-run. A killed session must surface as
    # `ActiveRecord::ConnectionFailed` rather than retry transparently.
    it "adapter #execute does not retry when allow_retry is not passed" do
      kill_current_session
      expect { ActiveRecord::Base.lease_connection.execute("SELECT * FROM dual") }.to raise_error(ActiveRecord::ConnectionFailed)
    end

    # `resolve_data_source_name` routes the `DBMS_UTILITY.NAME_RESOLVE`
    # call-out through `with_raw_connection(allow_retry: true)` in
    # `schema_statements.rb`. Pin that AR-layer retry recovers it after
    # a session kill — the SELECT-side counterparts above cover the
    # `perform_query` path, this covers the schema-introspection path.
    it "resolve_data_source_name recovers from a killed session via AR retry" do
      # Warm the connection so the killed session is the one we just used.
      ActiveRecord::Base.lease_connection.send(:resolve_data_source_name, "POSTS")
      kill_current_session
      expect(ActiveRecord::Base.lease_connection.send(:resolve_data_source_name, "POSTS")).not_to be_nil
    end

    it "raises NotImplementedError when the removed auto_retry accessor is used" do
      expect { ActiveRecord::Base.lease_connection.auto_retry = true }.to raise_error(NotImplementedError, /connection_retries:/)
      expect { ActiveRecord::Base.lease_connection.auto_retry }.to raise_error(NotImplementedError, /connection_retries:/)
    end

    # `lost_connection?` is the single source of truth for connection-loss
    # detection, consumed by the adapter-level `translate_exception` (→
    # `ConnectionFailed` → `with_raw_connection(allow_retry:)`). Pin every
    # code/message in the contract so changes to the retry layer can rely
    # on stable classification accuracy.
    describe "#lost_connection? coverage" do
      ActiveRecord::ConnectionAdapters::OracleEnhanced::LOST_CONNECTION_ERROR_CODES.each do |code|
        # ORA-00028 (session killed) and ORA-00031 (session marked for kill)
        # arrive around `ALTER SYSTEM KILL SESSION` — the latter during the
        # brief window before the target session has actually torn down.
        # The remaining codes (1012, 3113, 3114, 3135) cover varieties of
        # server-side disconnect. All must classify as lost.
        it "recognises ORA-#{code.to_s.rjust(5, '0')} via the shared Oracle error code list" do
          formatted = "ORA-#{code.to_s.rjust(5, '0')}: simulated"
          exception =
            if RUBY_ENGINE == "jruby"
              Java::JavaSql::SQLException.new(formatted, nil, code)
            else
              OCIError.new(formatted, code)
            end
          expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, exception)).to be true
        end
      end

      if RUBY_ENGINE == "jruby"
        # ojdbc17+ surfaces dropped-connection errors with a proper
        # SQLException#getErrorCode and an "ORA-17NNN:" prefix in the
        # message. The 17NNN range is JDBC-driver-only (the server never
        # sends ORA-17NNN back), so detection has to go through
        # JDBC_LOST_CONNECTION_ERROR_CODES rather than the shared list.
        ActiveRecord::ConnectionAdapters::OracleEnhanced::JDBCConnection::JDBC_LOST_CONNECTION_ERROR_CODES.each do |code|
          it "recognises ORA-#{code} via the JDBC driver error code list" do
            exception = Java::JavaSql::SQLException.new("ORA-#{code}: simulated", nil, code)
            expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, exception)).to be true
          end
        end

        # JDBC_LOST_CONNECTION_MESSAGE is the fallback for older ojdbc that
        # surfaces disconnects with getErrorCode == 0 and no ORA-NNNNN
        # prefix in the message.
        {
          "Closed Connection" => "Closed Connection",
          "Io exception:" => "Io exception: Connection reset by peer",
          "No more data to read from socket" => "No more data to read from socket",
          "IO Error:" => "IO Error: The Network Adapter could not establish the connection",
        }.each do |label, message|
          it "recognises message-only disconnects matching #{label.inspect}" do
            exception = Java::JavaSql::SQLException.new(message, nil, 0)
            expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, exception)).to be true
          end
        end

        # ORA-17009 ("Closed Statement") means only the Statement handle
        # is gone; the connection may still be alive. Treating it as lost
        # would discard a live session, so it must classify as not lost.
        # Cursor#close tolerates 17009 separately.
        it "does not treat ORA-17009 (Closed Statement) as a lost connection" do
          exception = Java::JavaSql::SQLException.new("ORA-17009: Closed Statement", nil, 17009)
          expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, exception)).to be false
        end

      else
        it "does not treat unrelated OCI error codes as a lost connection" do
          exception = OCIError.new("ORA-00001: unique constraint violated", 1)
          expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, exception)).to be false
        end
      end

      it "does not treat unrelated exception classes as a lost connection" do
        expect(ActiveRecord::Base.lease_connection.send(:lost_connection?, StandardError.new("bare"))).to be false
      end
    end
  end

  describe "resolve_data_source_name" do
    before(:all) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      @conn = ActiveRecord::Base.lease_connection
      @owner = CONNECTION_PARAMS[:username].upcase
    end

    def resolve(name)
      @conn.send(:resolve_data_source_name, name)
    end

    it "should resolve existing table" do
      @conn.execute "CREATE TABLE test_employees (first_name VARCHAR2(20))"
      expect(resolve("test_employees")).to eq([@owner, "TEST_EMPLOYEES"])
      @conn.drop_table("test_employees", if_exists: true)
    end

    it "should not resolve non-existing table" do
      expect { resolve("test_xxx") }.to raise_error(ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException)
    end

    it "should resolve table in other schema" do
      expect(resolve("sys.dual")).to eq(["SYS", "DUAL"])
    end

    it "should resolve table in other schema if the schema and table are in different cases" do
      expect(resolve("SYS.dual")).to eq(["SYS", "DUAL"])
    end

    it "should resolve existing view" do
      @conn.execute "CREATE TABLE test_employees (first_name VARCHAR2(20))"
      @conn.execute "CREATE VIEW test_employees_v AS SELECT * FROM test_employees"
      expect(resolve("test_employees_v")).to eq([@owner, "TEST_EMPLOYEES_V"])
      @conn.drop_if_exists("VIEW", "test_employees_v")
      @conn.drop_table("test_employees", if_exists: true)
    end

    it "should resolve view in other schema" do
      expect(resolve("sys.v_$version")).to eq(["SYS", "V_$VERSION"])
    end

    it "should resolve existing materialized view" do
      @conn.execute "CREATE TABLE test_employees (first_name VARCHAR2(20))"
      @conn.execute "CREATE MATERIALIZED VIEW test_employees_mv AS SELECT * FROM test_employees"
      expect(resolve("test_employees_mv")).to eq([@owner, "TEST_EMPLOYEES_MV"])
      @conn.drop_if_exists("MATERIALIZED VIEW", "test_employees_mv")
      @conn.drop_table("test_employees", if_exists: true)
    end

    it "should resolve existing private synonym" do
      @conn.execute "CREATE SYNONYM test_dual FOR sys.dual"
      expect(resolve("test_dual")).to eq(["SYS", "DUAL"])
      @conn.drop_if_exists("SYNONYM", "test_dual")
    end

    it "should resolve existing public synonym" do
      expect(resolve("all_tables")).to eq(["SYS", "ALL_TABLES"])
    end

    # Exercises all five catalog paths (table, view, materialized view,
    # private synonym, public synonym) for one underlying table in a single
    # run. The individual cases above use disjoint fixtures; this one proves
    # NAME_RESOLVE stays consistent when a private and a public synonym to
    # the same table coexist, and that a materialized view created on the
    # same base table resolves to the MV name (not the base table) as a
    # sibling data source.
    it "resolves table, view, materialized view, private synonym and public synonym for the same underlying table" do
      @conn.execute "CREATE TABLE test_describe_all (id NUMBER)"
      @conn.execute "CREATE VIEW test_describe_all_v AS SELECT * FROM test_describe_all"
      @conn.execute "CREATE MATERIALIZED VIEW test_describe_all_mv AS SELECT * FROM test_describe_all"
      @conn.execute "CREATE SYNONYM test_describe_all_syn FOR test_describe_all"
      @conn.execute "CREATE PUBLIC SYNONYM test_describe_all_pub FOR #{@owner}.test_describe_all"

      expect(resolve("test_describe_all")).to eq([@owner, "TEST_DESCRIBE_ALL"])
      expect(resolve("test_describe_all_v")).to eq([@owner, "TEST_DESCRIBE_ALL_V"])
      expect(resolve("test_describe_all_mv")).to eq([@owner, "TEST_DESCRIBE_ALL_MV"])
      expect(resolve("test_describe_all_syn")).to eq([@owner, "TEST_DESCRIBE_ALL"])
      expect(resolve("test_describe_all_pub")).to eq([@owner, "TEST_DESCRIBE_ALL"])
    ensure
      @conn.drop_if_exists("PUBLIC SYNONYM", "test_describe_all_pub")
      @conn.drop_if_exists("SYNONYM", "test_describe_all_syn")
      @conn.drop_if_exists("MATERIALIZED VIEW", "test_describe_all_mv")
      @conn.drop_if_exists("VIEW", "test_describe_all_v")
      @conn.drop_table("test_describe_all", if_exists: true)
    end

    # Mixed-case quoted identifiers need per-dotted-part quoting before
    # reaching DBMS_UTILITY.NAME_RESOLVE: the schema should be upcased and
    # left unquoted, but the case-preserving table name must be wrapped in
    # double quotes so Oracle doesn't uppercase it away.
    it "should resolve a mixed-case quoted table qualified with its owner" do
      @conn.execute %{CREATE TABLE "test_Mixed_Case_Desc" (id NUMBER)}
      expect(resolve(%{#{@owner}.test_Mixed_Case_Desc})).to eq([@owner, "test_Mixed_Case_Desc"])
    ensure
      @conn.drop_table "test_Mixed_Case_Desc", if_exists: true
    end

    # Local objects shadow same-named public synonyms — the precedence the
    # legacy SQL encoded explicitly (ORDER BY DECODE(owner, 'PUBLIC', 2, 1)).
    # NAME_RESOLVE relies on Oracle's parser rules for the same outcome.
    # CREATE statements are not rescued so a future identifier-too-long
    # regression cannot silently turn this into a no-op (see the sibling
    # private-vs-public spec for the full story).
    it "prefers a local table over a same-named public synonym" do
      @conn.execute "CREATE TABLE test_prec_local (id NUMBER)"
      @conn.execute "CREATE PUBLIC SYNONYM test_prec_local FOR sys.dual"
      expect(resolve("test_prec_local")).to eq([@owner, "TEST_PREC_LOCAL"])
    ensure
      @conn.drop_if_exists("PUBLIC SYNONYM", "test_prec_local")
      @conn.drop_table("test_prec_local", if_exists: true)
    end

    # Local objects (and private synonyms in the current schema) shadow
    # same-named public synonyms — the precedence the legacy SQL encoded
    # explicitly. NAME_RESOLVE relies on Oracle's parser rules for the
    # same outcome.
    #
    # Identifiers are kept under 30 characters so the spec works on Oracle
    # 11g XE (identifier max length 30) as well as 12.2+ (max 128). CREATE
    # statements are not rescued — a `rescue nil` here previously hid a
    # silent ORA-00972 (identifier too long) on 11g, which left only the
    # PUBLIC SYNONYM in place and made resolve return [SYS, DUAL].
    it "prefers a private synonym over a same-named public synonym" do
      @conn.execute "CREATE TABLE test_prec_target (id NUMBER)"
      @conn.execute "CREATE SYNONYM test_prec_syn FOR test_prec_target"
      @conn.execute "CREATE PUBLIC SYNONYM test_prec_syn FOR sys.dual"
      expect(resolve("test_prec_syn")).to eq([@owner, "TEST_PREC_TARGET"])
    ensure
      @conn.drop_if_exists("PUBLIC SYNONYM", "test_prec_syn")
      @conn.drop_if_exists("SYNONYM", "test_prec_syn")
      @conn.drop_table("test_prec_target", if_exists: true)
    end

    it "raises ArgumentError for malformed identifiers with empty parts" do
      expect { resolve("schema..table") }.to raise_error(ArgumentError, /malformed identifier/)
    end

    it "raises ArgumentError for an unbalanced double quote" do
      expect { resolve(%{"foo}) }.to raise_error(ArgumentError, /malformed identifier/)
    end

    it "raises ArgumentError for a three-part name" do
      expect { resolve(%{schema."table".extra}) }.to raise_error(ArgumentError, /malformed identifier/)
    end

    it "doubles embedded double-quote characters when wrapping an unquoted identifier" do
      result = @conn.send(:normalize_name_for_name_resolve, %{Test"x})
      expect(result).to eq(%{"Test""x"})
    end

    # DBMS_UTILITY.NAME_RESOLVE chases synonyms server-side, so a circular
    # chain surfaces as ORA-00980 ("synonym translation is no longer valid")
    # rather than SQL's ORA-01775 ("looping chain of synonyms"). The thing
    # that matters either way: no Ruby-side stack overflow, a clean
    # ConnectionException.
    it "raises when synonym resolution produces a looping chain" do
      @conn.execute "CREATE SYNONYM test_cycle_a FOR test_cycle_b"
      @conn.execute "CREATE SYNONYM test_cycle_b FOR test_cycle_a"
      expect { resolve("test_cycle_a") }.to raise_error(
        ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException,
        /ORA-00980/
      )
    ensure
      @conn.drop_if_exists("SYNONYM", "test_cycle_a")
      @conn.drop_if_exists("SYNONYM", "test_cycle_b")
    end

    it "raises when a multi-hop synonym chain eventually revisits an earlier link" do
      @conn.execute "CREATE SYNONYM test_cycle_a FOR test_cycle_b"
      @conn.execute "CREATE SYNONYM test_cycle_b FOR test_cycle_c"
      @conn.execute "CREATE SYNONYM test_cycle_c FOR test_cycle_a"
      expect { resolve("test_cycle_a") }.to raise_error(
        ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException,
        /ORA-00980/
      )
    ensure
      @conn.drop_if_exists("SYNONYM", "test_cycle_a")
      @conn.drop_if_exists("SYNONYM", "test_cycle_b")
      @conn.drop_if_exists("SYNONYM", "test_cycle_c")
    end

    it "raises ArgumentError when the name contains a db link" do
      expect { resolve("test@db_link") }.to raise_error(ArgumentError, /db link is not supported/)
    end

    it "raises ConnectionException for a non-existent object" do
      expect { resolve("test_nonexistent_object_xyz") }.to raise_error(
        ActiveRecord::ConnectionAdapters::OracleEnhanced::ConnectionException,
        /does it exist/
      )
    end

    it "preserves dots inside a quoted identifier" do
      result = @conn.send(:normalize_name_for_name_resolve, %{"Foo.Bar"})
      expect(result).to eq(%{"Foo.Bar"})
    end

    it "preserves dots inside the quoted part of a schema-qualified name" do
      result = @conn.send(:normalize_name_for_name_resolve, %{SCHEMA."Foo.Bar"})
      expect(result).to eq(%{SCHEMA."Foo.Bar"})
    end

    # The lookup runs DBMS_UTILITY.NAME_RESOLVE wrapped in
    # `instrumenter.instrument` (sql.active_record, name: "SCHEMA"),
    # so it shows up in logging and instrumentation subscribers.
    # Lock that in so a future refactor can't silently drop the
    # instrumentation.
    it "emits a SCHEMA sql.active_record event for the catalog lookup" do
      @conn.execute "CREATE TABLE test_employees (first_name VARCHAR2(20))"
      events = []
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        events << payload
      end
      resolve("test_employees")
      expect(events.map { |p| p[:name] }).to include("SCHEMA")
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
      @conn.drop_table("test_employees", if_exists: true)
    end
  end
end
