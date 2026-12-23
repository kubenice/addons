# Contributing

An addon is a chart in `charts/<engine>` and a live test in `test/<engine>.sh`. Start from `mariadb`. CI finds both by their names.

## Run the checks

```sh
hack/check.sh mariadb   # seconds, no cluster
test/e2e.sh mariadb     # about ten minutes, in a throwaway k3d cluster
```

You need docker with buildx, helm, k3d, jq and [yq](https://github.com/mikefarah/yq). The scripts also look for tools in `bin/`, which git ignores.

The live test creates a database, writes to it, backs it up and restores it. It also upgrades through every version in the chart and installs a newer chart while a database runs. A new addon needs the same coverage, except for features the engine doesn't have.

## Images

Use the image that the project publishes itself. Take Docker's official images from `public.ecr.aws/docker/library`. A new registry has to be added to `sources` in `hack/check.sh`, and the pull request should say who publishes there.

Write the full version in the tag, such as `11.8.10`, and leave out the digest. KubeBlocks 1.0 compares the image in the pod's spec with the one the node reports, which never has the digest, so the database would stay in `Creating`. The image has to exist for amd64 and arm64.

## Changing a chart that people already use

KubeBlocks keeps reading the chart's objects while a database runs, so a careless change can restart or break it.

- Never remove a version or change its image. KubeBlocks applies that to every database on the version at once.
- Raise the chart version for every change. CI refuses other content under a version that is already published. Each part of the version is one digit, because KubeBlocks sorts the definitions as text.
- Put the chart version at the end of every object's name, and keep the object with `helm.sh/resource-policy: keep`. ClusterDefinition and ComponentVersion are the exceptions: all chart versions share them.

A push to `main` publishes and signs the chart versions that aren't out yet.

## Licences

Contributions are under Apache-2.0. You may adapt charts from [kubeblocks-addons](https://github.com/apecloud/kubeblocks-addons), which has the same licence; say so in the chart's README and list what you changed. Don't copy code from KubeBlocks itself, which is AGPL-3.0.

Sign off your commits with `git commit -s` and use [Conventional Commits](https://www.conventionalcommits.org).
