# shellcheck shell=bash disable=SC2034,SC2154 # sourced by e2e.sh, which reads and sets these
topology=standalone backup=mariadb-backup param=max_connections param_value=300

# query DATABASE SQL [HOST PORT] logs in over TCP, through the Service unless told otherwise.
query() {
  # shellcheck disable=SC2016 # expanded in the pod
  kubectl -n lab exec "$1-mariadb-0" -c mariadb -- sh -c \
    'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb --host="$1" --port="$2" --skip-ssl-verify-server-cert --user=root --batch --skip-column-names -e "$3"' \
    sh "${3:-$1-mariadb}" "${4:-3306}" "$2"
}
put() { query "$1" "CREATE DATABASE lab; CREATE TABLE lab.answers (id INT PRIMARY KEY, value INT) ENGINE=InnoDB; INSERT INTO lab.answers VALUES (1, 42)"; }
get() { query "$1" "SELECT value FROM lab.answers WHERE id = 1" "${@:2}"; }
version_of() { query "$1" "SELECT SUBSTRING_INDEX(VERSION(), '-', 1)"; }
param_now() { query "$1" "SELECT @@GLOBAL.$param"; }
buffer_pool() { query "$1" 'SELECT @@GLOBAL.innodb_buffer_pool_size'; }

check() {
  expect "the buffer pool is half of the memory" "$(buffer_pool "$1")" 268435456
  # KubeNice draws its charts from these.
  local metrics name
  metrics="$(kubectl get --raw "/api/v1/namespaces/lab/pods/$1-mariadb-0:9104/proxy/metrics")"
  expect "the exporter reports mysql_up" "$(awk '$1 == "mysql_up" { print $2 }' <<<"$metrics")" 1
  for name in mysql_global_status_threads_connected mysql_global_status_threads_running mysql_global_status_queries \
    mysql_global_status_slow_queries mysql_global_status_innodb_buffer_pool_reads \
    mysql_global_status_innodb_buffer_pool_read_requests mysql_global_variables_max_connections; do
    grep -q "^$name " <<<"$metrics" || { echo "the exporter does not report $name" >&2; return 1; }
  done
}
scaled() { expect "the buffer pool follows the memory" "$(buffer_pool "$1")" 536870912; }
