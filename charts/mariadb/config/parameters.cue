// Accepted by MariaDB 10.11, 11.4 and 11.8 alike.
#MariaDBParameter: {
	// Seconds the binary logs stay on the volume, 0 for ever; a restore to a point in time uses copies of them.
	binlog_expire_logs_seconds?: int & >=0 & <=8553600 | *86400

	// Default collation of new databases.
	collation_server?: string & ("utf8mb4_general_ci" | "utf8mb4_unicode_ci" | "utf8mb4_unicode_520_ci" | "utf8mb4_bin") | *"utf8mb4_general_ci"

	// Seconds the server waits for a connect packet.
	connect_timeout?: int & >=2 & <=31536000 | *10

	// Time zone of new sessions: SYSTEM or an offset such as +07:00.
	default_time_zone?: string & =~"^(SYSTEM|[+-](0[0-9]|1[0-2]):[0-5][0-9]|\\+13:00)$" | *"SYSTEM"

	// Whether scheduled events run.
	event_scheduler?: string & ("ON" | "OFF" | "DISABLED") | *"OFF"

	// Longest result of GROUP_CONCAT(), in bytes.
	group_concat_max_len?: int & >=4 & <=4294967295 | *1048576 @storeResource()

	// Seconds before the connection of an idle transaction is closed, 0 for never.
	idle_transaction_timeout?: int & >=0 & <=31536000 | *0

	// Memory for InnoDB data and indexes, in bytes; follows the memory limit until it is set.
	innodb_buffer_pool_size?: int & >=33554432 & <=17592186044416 @storeResource()

	// When the redo log reaches the disk: 1 at every commit, 0 and 2 about once a second.
	innodb_flush_log_at_trx_commit?: int & >=0 & <=3 | *1

	// I/O operations a second for background work.
	innodb_io_capacity?: int & >=100 & <=4294967295 | *200

	// I/O operations a second when background work falls behind.
	innodb_io_capacity_max?: int & >=100 & <=4294967295

	// Seconds a transaction waits for a row lock.
	innodb_lock_wait_timeout?: int & >=0 & <=100000000 | *50

	// Buffer for redo log writes, in bytes.
	innodb_log_buffer_size?: int & >=2097152 & <=1073741824 | *16777216 @storeResource()

	// Size of the redo log, in bytes.
	innodb_log_file_size?: int & >=4194304 & <=549755813888 | *100663296 @storeResource()

	// Highest share of changed pages in the buffer pool, in percent.
	innodb_max_dirty_pages_pct?: number & >=0 & <=99.999 | *90.0

	// Whether every deadlock is written to the error log.
	innodb_print_all_deadlocks?: string & ("ON" | "OFF") | *"OFF"

	// Threads for InnoDB reads.
	innodb_read_io_threads?: int & >=1 & <=64 | *4

	// Threads for InnoDB writes.
	innodb_write_io_threads?: int & >=2 & <=64 | *4

	// Seconds before an idle interactive connection is closed.
	interactive_timeout?: int & >=1 & <=31536000 | *28800

	// Buffer for joins without an index, in bytes per join.
	join_buffer_size?: int & >=128 & <=4294967295 | *262144 @storeResource()

	// Whether clients may use LOAD DATA LOCAL.
	local_infile?: string & ("ON" | "OFF") | *"ON"

	// Seconds a statement waits for a metadata lock.
	lock_wait_timeout?: int & >=0 & <=31536000 | *86400

	// Where the slow query log goes.
	log_output?: string & ("FILE" | "TABLE" | "NONE") | *"FILE"

	// Whether the slow query log includes queries that use no index.
	log_queries_not_using_indexes?: string & ("ON" | "OFF") | *"OFF"

	// Seconds after which a query counts as slow.
	long_query_time?: number & >=0 & <=31536000 | *10.0

	// Largest packet or row, in bytes.
	max_allowed_packet?: int & >=1024 & <=1073741824 | *16777216 @storeResource()

	// Most client connections at a time.
	max_connections?: int & >=10 & <=100000 | *151

	// Largest MEMORY table, in bytes.
	max_heap_table_size?: int & >=16384 & <=4294966272 | *16777216 @storeResource()

	// Seconds before a statement is stopped, 0 for never.
	max_statement_time?: number & >=0 & <=31536000 | *0.0

	// Most connections of one account at a time, 0 for no limit.
	max_user_connections?: int & >=0 & <=100000 | *0

	// Seconds the server waits for more data from a client.
	net_read_timeout?: int & >=1 & <=31536000 | *30

	// Seconds the server waits for a client to take data.
	net_write_timeout?: int & >=1 & <=31536000 | *60

	// Whether the performance schema collects data; it takes memory.
	performance_schema?: string & ("ON" | "OFF") | *"OFF"

	// Buffer for table scans, in bytes per scan.
	read_buffer_size?: int & >=8192 & <=2147479552 | *131072 @storeResource()

	// Whether slow queries are logged, in the data directory.
	slow_query_log?: string & ("ON" | "OFF") | *"OFF"

	// Buffer for sorting, in bytes per session.
	sort_buffer_size?: int & >=1024 & <=4294967295 | *2097152 @storeResource()

	// SQL modes, separated by commas.
	sql_mode?: string & =~"^((ALLOW_INVALID_DATES|ANSI|ANSI_QUOTES|ERROR_FOR_DIVISION_BY_ZERO|HIGH_NOT_PRECEDENCE|IGNORE_SPACE|NO_AUTO_CREATE_USER|NO_AUTO_VALUE_ON_ZERO|NO_BACKSLASH_ESCAPES|NO_ENGINE_SUBSTITUTION|NO_UNSIGNED_SUBTRACTION|NO_ZERO_DATE|NO_ZERO_IN_DATE|ONLY_FULL_GROUP_BY|PAD_CHAR_TO_FULL_LENGTH|PIPES_AS_CONCAT|REAL_AS_FLOAT|STRICT_ALL_TABLES|STRICT_TRANS_TABLES|TRADITIONAL)(,(ALLOW_INVALID_DATES|ANSI|ANSI_QUOTES|ERROR_FOR_DIVISION_BY_ZERO|HIGH_NOT_PRECEDENCE|IGNORE_SPACE|NO_AUTO_CREATE_USER|NO_AUTO_VALUE_ON_ZERO|NO_BACKSLASH_ESCAPES|NO_ENGINE_SUBSTITUTION|NO_UNSIGNED_SUBTRACTION|NO_ZERO_DATE|NO_ZERO_IN_DATE|ONLY_FULL_GROUP_BY|PAD_CHAR_TO_FULL_LENGTH|PIPES_AS_CONCAT|REAL_AS_FLOAT|STRICT_ALL_TABLES|STRICT_TRANS_TABLES|TRADITIONAL))*)?$" | *"STRICT_TRANS_TABLES,ERROR_FOR_DIVISION_BY_ZERO,NO_AUTO_CREATE_USER,NO_ENGINE_SUBSTITUTION"

	// Table definitions kept open.
	table_definition_cache?: int & >=400 & <=2097152 | *400

	// Tables kept open for all connections.
	table_open_cache?: int & >=10 & <=1048576 | *2000

	// Threads kept for new connections.
	thread_cache_size?: int & >=0 & <=16384

	// Largest temporary table in memory, in bytes.
	tmp_table_size?: int & >=1024 & <=4294967295 | *16777216 @storeResource()

	// Default isolation level of transactions.
	transaction_isolation?: string & ("READ-UNCOMMITTED" | "READ-COMMITTED" | "REPEATABLE-READ" | "SERIALIZABLE") | *"REPEATABLE-READ"

	// Seconds before an idle connection is closed.
	wait_timeout?: int & >=1 & <=31536000 | *28800

	// What the template sets and nobody edits, such as datadir.
	...
}

[SectionName=_]: #MariaDBParameter
