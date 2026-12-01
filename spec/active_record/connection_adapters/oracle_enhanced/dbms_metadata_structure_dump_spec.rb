# frozen_string_literal: true

# Tests for the DBMS_METADATA-backed structure_dump path.
#
# Unlike `structure_dump_spec.rb`, which assumes the legacy ALL_*-based
# implementation and asserts on exact DDL text, this file exercises the
# default backend (DBMS_METADATA) and asserts only on the *shape* the dump
# is required to produce: each call returns a non-empty SQL stream, the
# stream contains the expected statement keyword for each kind of object,
# and the stream is reloadable on a fresh schema via
# `execute_structure_dump`.
#
# This mirrors how `pg_dump` and `mysqldump` are tested upstream: the
# implementation's exact byte output is not part of the contract;
# round-trip-loadability is.
RSpec.describe "OracleEnhancedAdapter DBMS_METADATA structure dump" do
  include SchemaSpecHelper

  before(:all) do
    ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
    @conn = ActiveRecord::Base.lease_connection
  end

  before(:each) do
    schema_define do
      drop_table :test_dbms_metadata_comments, if_exists: true
      drop_table :test_dbms_metadata_children, if_exists: true
      drop_table :test_dbms_metadata_posts, if_exists: true
    end
  end

  after(:each) do
    schema_define do
      drop_table :test_dbms_metadata_comments, if_exists: true
      drop_table :test_dbms_metadata_children, if_exists: true
      drop_table :test_dbms_metadata_posts, if_exists: true
    end
  end

  describe "structure_dump_method selection" do
    it "defaults to :auto" do
      expect(ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method).to eq(:auto)
    end

    it ":auto resolves to :dbms_metadata on Oracle 12.1+" do
      original = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method
      skip "requires Oracle 12.1+" unless @conn.use_dbms_metadata_dump?
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = :auto
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
      end
      dump = @conn.structure_dump
      # DBMS_METADATA always quotes identifiers; data_dictionary does not.
      expect(dump).to match(/CREATE TABLE\s+"TEST_DBMS_METADATA_POSTS"/i)
    ensure
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = original
    end

    it "delegates to the data-dictionary backend when set to :data_dictionary" do
      original = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = :data_dictionary
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
      end
      dump = @conn.structure_dump
      expect(dump).to match(/test_dbms_metadata_posts/i)
    ensure
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = original
    end

    it "raises ArgumentError for an unknown value" do
      original = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = :bogus
      expect { @conn.structure_dump }.to raise_error(ArgumentError, /Unknown structure_dump_method :bogus/)
    ensure
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = original
    end

    it "raises ArgumentError when :dbms_metadata is forced on a pre-12.1 server" do
      original = ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method
      skip "this case is only reachable on Oracle < 12.1" if @conn.use_dbms_metadata_dump?
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = :dbms_metadata
      expect { @conn.structure_dump }.to raise_error(
        ArgumentError, /:dbms_metadata requires Oracle 12\.1 or later/
      )
    ensure
      ActiveRecord::ConnectionAdapters::OracleEnhancedAdapter.structure_dump_method = original
    end
  end

  describe "structure_dump (DBMS_METADATA path)" do
    before(:each) do
      skip "requires Oracle 12.1+ for the DBMS_METADATA path" unless @conn.use_dbms_metadata_dump?
    end

    it "emits CREATE TABLE for each table" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
          t.text :body
          t.timestamps
        end
      end
      dump = @conn.structure_dump
      expect(dump).to match(/CREATE TABLE\s+"?TEST_DBMS_METADATA_POSTS"?/i)
    end

    it "includes indexes as separate CREATE INDEX statements" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
        add_index :test_dbms_metadata_posts, :title, name: "ix_test_dbms_metadata_title"
      end
      dump = @conn.structure_dump
      expect(dump).to match(/CREATE\s+(?:UNIQUE\s+)?INDEX\s+"?IX_TEST_DBMS_METADATA_TITLE"?/i)
    end

    it "preserves the INVISIBLE keyword when DBMS_METADATA dumps an INVISIBLE index" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
        add_index :test_dbms_metadata_posts, :title, name: "ix_dbms_meta_invisible", enabled: false
      end
      dump = @conn.structure_dump
      invisible_idx_stmt = dump.split("\n\n/\n\n").find do |stmt|
        stmt.match?(/CREATE\s+(?:UNIQUE\s+)?INDEX\s+"?IX_DBMS_META_INVISIBLE"?/i)
      end
      expect(invisible_idx_stmt).not_to be_nil
      expect(invisible_idx_stmt).to match(/\bINVISIBLE\b/i)
    end

    # Constraint-backed indexes (PRIMARY KEY / UNIQUE) are inlined into
    # the CREATE TABLE DDL by CONSTRAINTS=TRUE and are therefore skipped
    # by the standalone-INDEX loop. If they happen to be INVISIBLE, the
    # dump must restore that state with an explicit `ALTER INDEX`
    # statement; otherwise a re-load would silently bring the index back
    # as VISIBLE.
    it "emits ALTER INDEX ... INVISIBLE for an INVISIBLE constraint-backed index" do
      with_implicit_unique_constraint_enabled do
        schema_define do
          create_table :test_dbms_meta_inv_uniq, force: true do |t|
            t.string :email
          end
          add_index :test_dbms_meta_inv_uniq, :email,
                    unique: true, name: "ix_dbms_meta_inv_uniq", enabled: false
        end

        dump = @conn.structure_dump
        alter_stmt = dump.split("\n\n/\n\n").find do |stmt|
          stmt.match?(/\AALTER\s+INDEX\s+"?IX_DBMS_META_INV_UNIQ"?\s+INVISIBLE\s*\z/i)
        end
        expect(alter_stmt).not_to be_nil
      end
    ensure
      schema_define { drop_table :test_dbms_meta_inv_uniq, if_exists: true }
    end

    it "emits referential constraints as ALTER TABLE … ADD CONSTRAINT after the tables" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
        create_table :test_dbms_metadata_children, force: true do |t|
          t.references :test_dbms_metadata_post, foreign_key: { to_table: :test_dbms_metadata_posts }
        end
      end
      dump = @conn.structure_dump
      expect(dump).to match(/ALTER\s+TABLE\s+"?TEST_DBMS_METADATA_CHILDREN"?\s+ADD\s+CONSTRAINT/i)
      expect(dump).to match(/REFERENCES\s+"?TEST_DBMS_METADATA_POSTS"?/i)
    end

    it "emits NOVALIDATE for check constraints added with validate: false" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.integer :price
        end
      end
      @conn.add_check_constraint(:test_dbms_metadata_posts, "price > 0", name: "dbms_meta_novalidate_chk", validate: false)
      dump = @conn.structure_dump
      expect(dump).to match(/CONSTRAINT\s+"DBMS_META_NOVALIDATE_CHK"\s+CHECK\s*\(.+\)\s+.*\bNOVALIDATE\b/im)
    end

    it "emits DISABLE for check constraints added with enforced: false" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.integer :price
        end
      end
      @conn.add_check_constraint(:test_dbms_metadata_posts, "price > 0", name: "dbms_meta_disable_validate_chk", enforced: false)
      @conn.add_check_constraint(:test_dbms_metadata_posts, "price > 1", name: "dbms_meta_disable_chk", enforced: false, validate: false)
      dump = @conn.structure_dump
      expect(dump).to match(/CONSTRAINT\s+"DBMS_META_DISABLE_VALIDATE_CHK"\s+CHECK\s*\(price > 0\)\s+DISABLE\s+VALIDATE\b/i)
      expect(dump).to match(/CONSTRAINT\s+"DBMS_META_DISABLE_CHK"\s+CHECK\s*\(price > 1\)\s+DISABLE\b(?!\s+VALIDATE)/i)
    end

    it "emits NOVALIDATE for foreign keys added with validate: false" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
        create_table :test_dbms_metadata_children, force: true do |t|
          t.references :test_dbms_metadata_post
        end
      end
      @conn.add_foreign_key :test_dbms_metadata_children, :test_dbms_metadata_posts,
                            column: :test_dbms_metadata_post_id,
                            name: "dbms_meta_novalidate_fk", validate: false
      dump = @conn.structure_dump
      expect(dump).to match(/CONSTRAINT\s+"DBMS_META_NOVALIDATE_FK"\s+FOREIGN\s+KEY.+REFERENCES\s+"TEST_DBMS_METADATA_POSTS".+\bNOVALIDATE\b/im)
    end

    it "emits COMMENT ON TABLE / COMMENT ON COLUMN for documented tables" do
      schema_define do
        create_table :test_dbms_metadata_comments, force: true, comment: "table-level comment" do |t|
          t.string :title, comment: "column-level comment"
        end
      end
      dump = @conn.structure_dump
      expect(dump).to match(/COMMENT\s+ON\s+TABLE\s+"?TEST_DBMS_METADATA_COMMENTS"?\s+IS\s+'table-level comment'/i)
      expect(dump).to match(/COMMENT\s+ON\s+COLUMN\s+"?TEST_DBMS_METADATA_COMMENTS"?\."?TITLE"?\s+IS\s+'column-level comment'/i)
    end

    it "suppresses storage and tablespace clauses (mysqldump / pg_dump --schema-only convention)" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
      end
      dump = @conn.structure_dump
      expect(dump).not_to match(/STORAGE\s*\(/i)
      expect(dump).not_to match(/TABLESPACE\s+/i)
      expect(dump).not_to match(/PCTFREE\s+/i)
    end

    it "splits a UNIQUE-constraint-with-named-backing-index into separate CREATE INDEX and ADD CONSTRAINT statements" do
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :email
        end
      end
      # Use the pre-8.2 implicit-constraint path so this Oracle 12.1+
      # DBMS_METADATA path test exercises the "unique index backed by a
      # same-name UNIQUE constraint" scenario it was written for.
      with_implicit_unique_constraint_enabled do
        schema_define do
          add_index :test_dbms_metadata_posts, :email, unique: true, name: "ix_test_dbms_metadata_email"
        end
      end
      dump = @conn.structure_dump
      stmts = dump.split("\n\n/\n\n")

      # `GET_DDL('TABLE', ...)` returns CREATE TABLE, CREATE UNIQUE INDEX,
      # and ALTER TABLE ... ADD CONSTRAINT ... USING INDEX as one CLOB
      # when the UNIQUE constraint references a named backing index.
      # `SQLTERMINATOR=TRUE` plus `split_dbms_metadata_sql_ddl` splits
      # them so each one is a separate dump entry; `structure_load`
      # would otherwise feed the whole CLOB as one statement and Oracle
      # would reject it with ORA-00922.
      create_index_stmts = stmts.select do |stmt|
        stmt.match?(/\ACREATE\s+UNIQUE\s+INDEX\s+"?IX_TEST_DBMS_METADATA_EMAIL"?/i)
      end
      expect(create_index_stmts.size).to eq(1)

      add_constraint_stmts = stmts.select do |stmt|
        stmt.match?(/\AALTER\s+TABLE\s+"?TEST_DBMS_METADATA_POSTS"?\s+ADD\s+CONSTRAINT\s+"?IX_TEST_DBMS_METADATA_EMAIL"?\s+UNIQUE/i)
      end
      expect(add_constraint_stmts.size).to eq(1)
    end

    # Round-trip regression for the same table shape: dump → drop → load
    # used to fail with ORA-00922 because the multi-statement `GET_DDL`
    # CLOB was sent to Oracle as a single statement.
    it "round-trips a UNIQUE-with-named-backing-index table through structure_dump/structure_load" do
      require "tempfile"
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :email
        end
      end
      # The pre-8.2 implicit-constraint path recreates the multi-statement
      # `GET_DDL` CLOB shape this regression test documents.
      with_implicit_unique_constraint_enabled do
        schema_define do
          add_index :test_dbms_metadata_posts, :email, unique: true, name: "ix_test_dbms_metadata_email"
        end
      end

      temp_file = Tempfile.create(["oracle_enhanced_roundtrip", ".sql"]).path
      config = ActiveRecord::Base.connection_db_config.configuration_hash

      begin
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(config, temp_file)
        ActiveRecord::Tasks::DatabaseTasks.drop(config)
        ActiveRecord::Tasks::DatabaseTasks.structure_load(config, temp_file)
        expect(@conn.table_exists?(:test_dbms_metadata_posts)).to be(true)
      ensure
        File.unlink(temp_file) if File.exist?(temp_file)
      end
    end

    # Round-trip regression for foreign keys: with SQLTERMINATOR=TRUE
    # the dependent FK DDL also ends with ';', so the dump must run it
    # through `split_dbms_metadata_sql_ddl` to strip the trailing
    # terminator. Otherwise the load raises ORA-00911 on the trailing ';'.
    it "round-trips foreign-key constraints through structure_dump/structure_load" do
      require "tempfile"
      schema_define do
        create_table :test_dbms_metadata_posts, force: true do |t|
          t.string :title
        end
        create_table :test_dbms_metadata_children, force: true do |t|
          t.integer :test_dbms_metadata_post_id
        end
        add_foreign_key :test_dbms_metadata_children, :test_dbms_metadata_posts,
                        column: :test_dbms_metadata_post_id, name: "fk_dbms_meta_rt"
      end

      temp_file = Tempfile.create(["oracle_enhanced_fk_rt", ".sql"]).path
      config = ActiveRecord::Base.connection_db_config.configuration_hash

      begin
        ActiveRecord::Tasks::DatabaseTasks.structure_dump(config, temp_file)
        ActiveRecord::Tasks::DatabaseTasks.drop(config)
        ActiveRecord::Tasks::DatabaseTasks.structure_load(config, temp_file)
        expect(@conn.table_exists?(:test_dbms_metadata_children)).to be(true)
        fk = @conn.foreign_keys(:test_dbms_metadata_children).find { |f| f.name == "fk_dbms_meta_rt" }
        expect(fk).not_to be_nil
      ensure
        File.unlink(temp_file) if File.exist?(temp_file)
      end
    end
  end

  describe "structure_dump_db_stored_code (DBMS_METADATA path)" do
    before(:each) do
      skip "requires Oracle 12.1+ for the DBMS_METADATA path" unless @conn.use_dbms_metadata_dump?
      @conn.drop_if_exists("PACKAGE", "test_dbms_metadata_pkg")
    end

    after(:each) do
      @conn.drop_if_exists("PACKAGE", "test_dbms_metadata_pkg")
    end

    it "emits a PACKAGE BODY only once" do
      @conn.execute <<~SQL
        CREATE OR REPLACE PACKAGE test_dbms_metadata_pkg AS
          FUNCTION add_one(p_id IN NUMBER) RETURN NUMBER;
        END test_dbms_metadata_pkg;
      SQL
      @conn.execute <<~SQL
        CREATE OR REPLACE PACKAGE BODY test_dbms_metadata_pkg AS
          FUNCTION add_one(p_id IN NUMBER) RETURN NUMBER IS
          BEGIN
            RETURN p_id + 1;
          END;
        END test_dbms_metadata_pkg;
      SQL
      dump = @conn.structure_dump_db_stored_code
      # `GET_DDL("PACKAGE", ...)` returns spec + body; selecting 'PACKAGE BODY'
      # in the source query as well would emit the body a second time.
      body_count = dump.scan(/PACKAGE\s+BODY\s+"?TEST_DBMS_METADATA_PKG"?/i).size
      expect(body_count).to eq(1)
    end

    # Note: a true round-trip (drop tables, replay full dump, verify) is
    # impractical here because `structure_dump` is whole-schema; replaying it
    # collides (ORA-00955) with sibling objects from other specs that share
    # the schema. The structural assertions above cover the dump's
    # output shape, which is the per-PR contract; full round-trip lives in
    # the database_tasks integration spec.
  end

  describe "schema: connection option" do
    before(:each) do
      schema_define do
        create_table :test_dbms_metadata_marker, force: true do |t|
          t.string :title
        end
      end
    end

    after(:each) do
      ActiveRecord::Base.establish_connection(CONNECTION_PARAMS)
      @conn = ActiveRecord::Base.lease_connection
      schema_define { drop_table :test_dbms_metadata_marker, if_exists: true }
    end

    it "queries against the schema configured via :schema, not the connecting user" do
      # Sanity: the default-user dump sees the marker.
      expect(@conn.structure_dump).to match(/CREATE TABLE\s+"TEST_DBMS_METADATA_MARKER"/i)

      ActiveRecord::Base.establish_connection(CONNECTION_WITH_SCHEMA_PARAMS)
      schema_conn = ActiveRecord::Base.lease_connection
      expect(schema_conn.current_schema).to eq(DATABASE_SCHEMA.upcase)
      # The marker belongs to DATABASE_USER; with :schema set the dump
      # walks the alternate schema and must not see it.
      expect(schema_conn.structure_dump).not_to match(/CREATE TABLE\s+"TEST_DBMS_METADATA_MARKER"/i)
    end
  end
end
