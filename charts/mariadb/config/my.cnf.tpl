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
