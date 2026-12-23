# AGENTS.md

Helm charts that add database engines to KubeBlocks, for KubeNice and for anyone who uses Helm. This repository is public.

- `CONTRIBUTING.md` holds the rules for the charts. To add an engine, follow "Add an engine" there step by step; to change a chart, read "Change a chart that people already use" first.
- An engine is done when `hack/check.sh <engine>` and `test/e2e.sh <engine>` pass. Report what the live test printed, and name every row of the table "What the chart needs" that the engine doesn't have.
- Don't weaken a shared check to get an engine through. If one doesn't fit the engine, say so and ask.
- A push to `main` publishes every chart version that isn't out yet, and a published version can't be changed. Work on a branch and open a pull request.
- Commits show an email address to everyone. Use the GitHub noreply address of the account.
