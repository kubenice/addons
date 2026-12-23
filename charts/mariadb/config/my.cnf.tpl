{{- $memory := getContainerMemory ( index $.podSpec.containers 0 ) }}
[mysqld]
datadir=/var/lib/mysql/data
character_set_server=utf8mb4
collation_server=utf8mb4_general_ci
{{- if ge $memory 2147483648 }}
innodb_buffer_pool_size={{ div ( mul $memory 7 ) 10 }}
{{- else if gt $memory 0 }}
innodb_buffer_pool_size={{ div $memory 2 }}
{{- end }}

# Binary logs, for a restore to a point in time. A committed transaction is in them even after a power cut.
log_bin=mariadb-bin
log_slave_updates=ON
binlog_format=ROW
sync_binlog=1
max_binlog_size=128M
binlog_expire_logs_seconds=86400
{{- if eq (index $ "TLS_ENABLED") "true" }}

# Clients may use TLS. They don't have to.
ssl_ca=/tls/ca.crt
ssl_cert=/tls/tls.crt
ssl_key=/tls/tls.key
{{- end }}
