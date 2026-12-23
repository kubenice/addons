# Galera
default_storage_engine=InnoDB
innodb_autoinc_lock_mode=2
wsrep_on=ON
# All nodes give a transaction the same number, so that the binary logs of one continue those of another.
wsrep_gtid_mode=ON
server_id=1
wsrep_provider=/usr/lib/galera/libgalera_smm.so
# Transactions a node missed while it was away. With more than this, it copies all data again.
wsrep_provider_options=gcache.size=512M
wsrep_slave_threads=4
wsrep_sst_method=mariabackup
# The account of the operating system user, which has no password.
wsrep_sst_auth=mysql:
