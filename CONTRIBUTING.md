# Contributing

An addon is a chart in `charts/<engine>` and a live test in `test/<engine>.sh`. CI finds both by their names, runs the same checks on every addon and publishes the chart once they pass.

## Add an engine

1. Read the engine's addon in [kubeblocks-addons](https://github.com/apecloud/kubeblocks-addons/tree/main/addons) first: its topologies, start scripts, failover and backups. Write down in the pull request what you take, and what you leave out and why. Two things often rule a part out: an image that only ApeCloud builds, and a KubeBlocks version newer than the one `test/e2e.sh` installs.
2. Choose the image by the rules under [Images](#images).
3. Copy `charts/mariadb` and change it until the chart has everything in the table below.
4. Copy `test/mariadb.sh` and fill it in, as described under [The live test](#the-live-test).
5. Run the checks:

   ```sh
   hack/check.sh <engine>   # seconds, no cluster
   test/e2e.sh <engine>     # ten to twenty minutes, in a throwaway k3d cluster
   ```

   You need docker with buildx, helm, k3d, jq and [yq](https://github.com/mikefarah/yq). The scripts also look for tools in `bin/`, which git ignores.
6. Add the engine to the table in the README and open a pull request.
7. After the merge, CI publishes the chart. GitHub makes the first package of an engine private, so that run fails and prints the page where an owner can make it public. Then run the job again.

An addon is ready for [KubeNice](https://github.com/kubenice/kubenice) when CI has published it. KubeNice carries its own copy of the chart, so a maintainer copies it there and runs KubeNice's own test of the engine.

### What the chart needs

| What people do in KubeNice | What makes it work |
| --- | --- |
| Pick an engine, a topology and a version | A ClusterDefinition and a ComponentVersion named `kubenice-<engine>`, a ComponentDefinition named `kubenice-<engine>-<chart version>`, and the engine's versions under `versions` in `values.yaml`, newest first |
| Connect, inside the cluster or through a node port | A service named `default`, and a system account with `initAccount: true` |
| Give the database more memory | A configuration computed from the memory limit, and `reRenderResourceTypes: [vscale]` in the ParamConfigRenderer |
| Give it more storage | A volume named `data` |
| Change parameters | A ParametersDefinition with a schema, a ParamConfigRenderer, and `externalManaged: true` on the configuration |
| Back up, by hand or on a schedule, and restore | An ActionSet, and a BackupPolicyTemplate with the method, an entry under `schedules` and the tool's image for every version |
| Restore to a point in time | A second method in the BackupPolicyTemplate, whose ActionSet is of the type `Continuous` and replays the logs in `postReady`. The method needs `targetVolumes` although it only reads from the server |
| Upgrade | A server that upgrades its own data when it starts, or does so in its start script |
| Encrypt connections | `tls` in the ComponentDefinition, and a configuration that turns it on when `TLS_ENABLED` is `true` |
| Run several servers and switch between them | A topology with a ComponentDefinition of its own: `roles`, a `roleProbe` that prints the role, a `switchover` action, and `roleSelector` in the service |
| See charts and alerts | An exporter that listens on a named port |

An engine that can't do one of these leaves out that row; say so in the pull request.

Backup and restore scripts must not print a password, not even when they fail.

The server has to stop when it is told to, even while it is starting. A start script that is process 1 loses the signal, and the pod then hangs until its grace period is over. See `preStop` in `charts/mariadb`.

A database of several servers has to come back by itself after a power cut on all of them, with the newest data. `scripts/galera-start.sh` in `charts/mariadb` shows how the servers agree on who starts first.

### The live test

`test/e2e.sh` goes through that table on a real cluster. It also starts a database on the chart that was published before, updates the chart, and checks that the database keeps running, can still be backed up and moves to the new chart when someone upgrades it. A new addon has no earlier chart, so it is updated from itself without its newest version.

A topology with several servers gets checks of its own. They write numbers the whole time while the primary changes and gets lost, servers are added, removed, restarted and rebuilt, all of them lose power, and the database is upgraded. Each step has a limit for how long writes may stop, and in the end every number the database confirmed has to be there.

CI runs the two halves at the same time. To run one of them, add `single` or `cluster` to the command.

`test/<engine>.sh` tells it how to talk to the engine:

| Name | What it is |
| --- | --- |
| `topology`, `component` | The topology to create and its component. `component` is the name of the addon unless you set it |
| `backup` | The backup method |
| `param`, `param_value` | A parameter to change, and a value that isn't its default |
| `client_image` | The image with the engine's client, for the pod that sends the queries |
| `put DATABASE` | Writes the value 42, and makes an empty place for numbers |
| `get DATABASE [HOST PORT]` | Prints that value, read through the Service or from the given address |
| `version_of DATABASE` | Prints the version the server reports |
| `param_now DATABASE` | Prints the parameter's value on the server |
| `check DATABASE` | Checks only this engine needs, such as the metrics that KubeNice draws |
| `scaled DATABASE` | Checks what has to follow a change of memory from 512 MiB to 1 GiB |

For restores to a point in time, set `log_backup` to the backup method that copies the logs, and add:

| Name | What it is |
| --- | --- |
| `put_more DATABASE` | Adds the value 43, and whatever a replay could miss or do twice, such as a user, a view and a trigger |
| `get_more DATABASE` | Prints 43 when all of that is there, once |
| `drop DATABASE` | Deletes the data |

For several servers, set `cluster_topology` to that topology and add:

| Name | What it is |
| --- | --- |
| `cluster_replicas`, `cluster_change` | How many servers to start with, and how many to add and remove. They are 3 and 2 unless you set them |
| `write DATABASE NUMBER` | Writes a number, and fails when the server doesn't confirm it |
| `written DATABASE` | Prints all numbers |
| `tls DATABASE` | Connects with nothing but the database's certificate authority |

KubeBlocks calls a restored database `Running` before its logs are replayed. The checks wait for the annotation `kubeblocks.io/restore-done` on the Component, and so should yours.

## Images

Use the image that the project publishes itself. Take Docker's official images from `public.ecr.aws/docker/library`. A new registry has to be added to `sources` in `hack/check.sh`, and the pull request should say who publishes there.

Write the full version in the tag, such as `11.8.10`, and leave out the digest. KubeBlocks 1.0 compares the image in the pod's spec with the one the node reports, which never has the digest, so the database would stay in `Creating`. The image has to exist for amd64 and arm64. All this goes for the images of backup and restore jobs too.

## Add a version of an engine

1. Put the new version at the top of `versions` in `charts/<engine>/values.yaml`. Keep the old ones, because databases still run them.
2. In `Chart.yaml`, raise `version` and set `appVersion` to the new version. Put the new chart version in the README too.
3. Run `hack/check.sh <engine>` and open a pull request. CI starts a database on the chart before yours, updates the chart, upgrades the database to the new version, and backs it up and restores it.
4. Merge. CI publishes and signs the chart. Databases that already run stay on their version until someone upgrades them.

## Change a chart that people already use

KubeBlocks keeps reading the chart's objects while a database runs, so a careless change can break it. `hack/check.sh` refuses a chart that breaks these rules.

- Raise the chart version for every change. Each part of the version is one digit, because KubeBlocks sorts the definitions as text.
- Put the chart version at the end of every object's name, and keep the object with `helm.sh/resource-policy: keep`. ClusterDefinition and ComponentVersion are the exceptions: all chart versions share them.
- Never remove a version, a topology or a component. KubeBlocks looks up the version of every running database in the ComponentVersion.
- Let the BackupPolicyTemplate name the ComponentDefinition of its own chart, and give it the backup image for every version.

An update of the chart restarts nothing. A database keeps its definition and its images until someone upgrades it, and only then gets what you changed. The upgrade has to send `componentDefinitionName: ""`, which stands for the newest definition. Without it the database gets the new version on its old definition, whose backup method doesn't know that version, and its backups never finish.

## Licences

Contributions are under Apache-2.0. You may adapt charts from [kubeblocks-addons](https://github.com/apecloud/kubeblocks-addons), which has the same licence; say so in the chart's README and list what you changed. Don't copy code from KubeBlocks itself, which is AGPL-3.0.

Sign off your commits with `git commit -s` and use [Conventional Commits](https://www.conventionalcommits.org).
