#!/bin/bash
# Prints what this node is doing: "primary" when it is part of a working cluster, "alone" when it runs but lost
# the others, "starting" while its server is not ready, or else its position on disk. "Primary" is Galera's word
# for the part of the cluster that has the majority.
status="$(mariadb --protocol=socket --skip-ssl --connect-timeout=2 --batch --skip-column-names -e \
  "SELECT GROUP_CONCAT(VARIABLE_VALUE ORDER BY VARIABLE_NAME) FROM information_schema.GLOBAL_STATUS
   WHERE VARIABLE_NAME IN ('WSREP_CLUSTER_STATUS', 'WSREP_READY')" 2>&1)"
case "$status" in
  # Applications use all connections, which they can only do on a server that works.
  Primary,ON | *"ERROR 1040 "*) echo primary ;;
  non-Primary,*) echo alone ;;
  *) if pidof mariadbd >/dev/null; then echo starting; else cat /tmp/position; fi ;;
esac
