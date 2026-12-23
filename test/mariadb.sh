# shellcheck shell=bash disable=SC2034,SC2154 # sourced by e2e.sh, which reads and sets these
topology=standalone backup=mariadb-backup param=max_connections param_value=300
log_backup=archive-binlog cluster_topology=galera
client_image="$(yq '.image + ":" + .versions[0]' charts/mariadb/values.yaml)"

# query DATABASE SQL [HOST PORT] logs in over TCP, through the Service unless told otherwise.
query() {
  # shellcheck disable=SC2016 # expanded in the pod
  password "$1" | kubectl -n lab exec -i client -- sh -c \
    'MYSQL_PWD="$(cat)" exec timeout 10 mariadb --host="$1" --port="$2" --connect-timeout=2 --skip-ssl-verify-server-cert --user=root \
      --batch --skip-column-names -e "$3"' \
    sh "${3:-$1-mariadb}" "${4:-3306}" "$2"
}
put() {
  query "$1" "CREATE DATABASE lab; CREATE TABLE lab.answers (id INT PRIMARY KEY, value INT) ENGINE=InnoDB; INSERT INTO lab.answers VALUES (1, 42);
    CREATE TABLE lab.numbers (n INT PRIMARY KEY) ENGINE=InnoDB"
}
get() { query "$1" "SELECT value FROM lab.answers WHERE id = 1" "${@:2}"; }
version_of() { query "$1" "SELECT SUBSTRING_INDEX(VERSION(), '-', 1)"; }
param_now() { query "$1" "SELECT @@GLOBAL.$param"; }
buffer_pool() { query "$1" 'SELECT @@GLOBAL.innodb_buffer_pool_size'; }

put_more() {
  query "$1" "CREATE USER more IDENTIFIED BY 'x1'; CREATE VIEW lab.view AS SELECT value + 1 AS value FROM lab.answers WHERE id = 1; GRANT SELECT ON lab.* TO more;
    CREATE TRIGGER lab.t AFTER INSERT ON lab.answers FOR EACH ROW INSERT INTO lab.numbers VALUES (NEW.id); INSERT INTO lab.answers VALUES (2, 43);
    CREATE TABLE lab.large (id INT PRIMARY KEY, value LONGBLOB) ENGINE=InnoDB; INSERT INTO lab.large VALUES (1, REPEAT('a', 7000000));
    UPDATE lab.large SET value = CONCAT(value, 'b')"
}
# get_more prints 43 when all that put_more did is there, once.
get_more() {
  query "$1" "SELECT value FROM lab.answers WHERE id = (SELECT n FROM lab.numbers) AND value = (SELECT value FROM lab.view)
    AND EXISTS (SELECT 1 FROM information_schema.USER_PRIVILEGES WHERE GRANTEE = '\\'more\\'@\\'%\\'')
    AND EXISTS (SELECT 1 FROM lab.large WHERE LENGTH(value) = 7000001)"
}
drop() { query "$1" "DROP DATABASE lab"; }

write() { query "$1" "INSERT INTO lab.numbers VALUES ($2)"; }
written() { query "$1" "SELECT n FROM lab.numbers"; }

# tls connects with nothing but the certificate authority of the database.
tls() {
  local ca cipher
  ca="$(kubectl -n lab exec "$1-mariadb-0" -c mariadb -- cat /tls/ca.crt)"
  # shellcheck disable=SC2016 # expanded in the pod
  cipher="$(password "$1" | kubectl -n lab exec -i client -- sh -c 'printf "%s\n" "$2" >/tmp/ca.crt; MYSQL_PWD="$(cat)" exec mariadb --host="$1" --user=root \
    --ssl-ca=/tmp/ca.crt --ssl-verify-server-cert --batch --skip-column-names -e "SHOW STATUS LIKE \"Ssl_cipher\""' \
    sh "$1-mariadb-0.$1-mariadb-headless.lab.svc.cluster.local" "$ca" | cut -f 2)"
  [[ -n "$cipher" ]] || { echo "the connection is not encrypted" >&2; return 1; }
  echo "  ok: a client that trusts its certificate authority connects with TLS"
}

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
