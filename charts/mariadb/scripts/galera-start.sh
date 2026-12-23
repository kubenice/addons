#!/bin/bash
# Starts one node of a Galera cluster. A node joins the others when they run. When none does, as after a power
# cut, the nodes compare what each has on disk, and the one with the newest data starts first.
set -euo pipefail
data=/var/lib/mysql/data
scripts="$(dirname "${BASH_SOURCE[0]}")"

trap 'exit 0' TERM # until the server takes over; process 1 gets no default handler
pause() { sleep "$1" & wait $!; }

# What is on disk: the number of the last transaction, whether this node was the last one to stop, and the same
# position as the server writes it, which is CLUSTER:NUMBER or CLUSTER:NUMBER,GTID. A new node has the number -2,
# restored data that comes from no cluster has -1.
position() {
  [[ -d "$data/mysql" ]] || { echo "-2 0 new"; return; }
  local uuid="" seqno=-1 safe=0 where
  if [[ -f "$data/grastate.dat" ]]; then
    uuid="$(awk '$1 == "uuid:" { print $2 }' "$data/grastate.dat")"
    seqno="$(awk '$1 == "seqno:" { print $2 }' "$data/grastate.dat")"
    safe="$(awk '$1 == "safe_to_bootstrap:" { print $2 }' "$data/grastate.dat")"
  fi
  where="$uuid:$seqno"
  if [[ "$seqno" == -1 ]]; then # it did not stop cleanly
    where="$(mariadbd --wsrep-recover --wsrep-cluster-address=gcomm:// --log-error=/dev/stderr 2>&1 | sed -n 's/.*Recovered position: *//p' | tail -n 1)"
    [[ -n "$where" ]] || { echo "cannot read the last transaction from the data" >&2; return 1; }
    seqno="${where##*:}"
  fi
  echo "${seqno%%,*} $safe $where"
}
mine="$(position)"
echo "$mine" >/tmp/position # for galera-state.sh
echo "on disk: $mine"

# Tells the other nodes, for as long as the container runs.
while :; do socat TCP-LISTEN:4569,reuseaddr,fork "EXEC:bash $scripts/galera-state.sh" || sleep 1; done 2>/dev/null &

# shellcheck disable=SC2016 # expanded by the other bash
ask() { timeout 5 bash -c 'exec 3<>"/dev/tcp/$1/4569" && cat <&3' sh "$1" 2>/dev/null || true; }

# newer A B tells whether position A goes before position B; both end with the number of the node.
newer() {
  local -a a b
  read -ra a <<<"$1"
  read -ra b <<<"$2"
  ((a[0] != b[0])) && { ((a[0] > b[0])); return; }
  ((a[1] != b[1])) && { ((a[1] > b[1])); return; }
  ((a[3] < b[3]))
}

IFS=, read -ra peers <<<"$NODES"
me="$(hostname)"
start=()
said=""
while :; do
  first=1 unknown=""
  for node in "${peers[@]}"; do
    name="${node%%.*}"
    [[ "$name" == "$me" ]] && continue
    answer="$(ask "$node")"
    case "$answer" in
      primary) start=(join); break 2 ;;
      "" | starting | alone) unknown+=" $name" ;;
      *) ! newer "$answer ${name##*-}" "$mine ${me##*-}" || first="" ;;
    esac
  done
  # The last node to stop has everything, so it needs no answer from the others.
  if [[ -n "$first" && (-z "$unknown" || "$mine" == *" 1 "*) ]]; then start=(first); break; fi
  now="waiting for${unknown:- the node with the newest data}"
  [[ "$now" == "$said" ]] || echo "$now"
  said="$now"
  pause 1
done

args=(
  "--wsrep-cluster-name=${CLUSTER//-/}" # longer than 32 characters, nodes don't understand each other
  "--wsrep-cluster-address=gcomm://$NODES"
  "--wsrep-node-name=$me"
  "--wsrep-node-address=$(hostname -i | awk '{ print $1 }')"
)
# Without it a server that didn't stop cleanly forgets where it was. It would then copy everything from another
# node, or start a cluster from which all others have to copy everything.
read -r seqno _ where <<<"$mine"
if ((seqno >= 0)); then
  args+=("--wsrep-start-position=$where")
  # Restored data has no such file. All nodes were restored from one backup, so with it nothing has to be copied.
  [[ -f "$data/grastate.dat" ]] || printf '# GALERA saved state\nversion: 2.1\nuuid: %s\nseqno: %s\nsafe_to_bootstrap: 0\n' \
    "${where%%:*}" "$seqno" >"$data/grastate.dat"
fi
if [[ "${start[0]}" == first ]]; then
  echo "starting the cluster"
  [[ ! -f "$data/grastate.dat" ]] || sed -i 's/^safe_to_bootstrap:.*/safe_to_bootstrap: 1/' "$data/grastate.dat"
  args+=(--wsrep-new-cluster)
else
  echo "joining the cluster"
  # An empty node gets everything from another one, so there is nothing for the entrypoint to create.
  if [[ ! -d "$data/mysql" ]]; then mkdir -p "$data"; exec mariadbd "${args[@]}"; fi
fi
exec docker-entrypoint.sh mariadbd "${args[@]}"
