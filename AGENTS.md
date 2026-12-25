# MyLabSkills lab-images

**This repository is public.** Everything committed here, and every PR, issue and CI log, can be read by anyone. Don't put in it any secret, internal hostname, account name, private inventory, or lab content.

Container images for lab environments: `control/` (learner terminal), `cli/` (vCluster and Helm CLIs), `project/` (project-lab toolchains), `linux/`, `kubernetes-node/`, and `kata-kernel/` (guest kernel archives). Each directory has its own Dockerfile, pinned downloads, `smoke.sh` and workflow in `.github/workflows/`. Branch: `main`.

## Commands

CI builds and smoke-tests each image on native AMD64 and ARM64; pull requests build only, and a push to `main` publishes `<tier>-<full-commit-sha>`. To test an unpublished image end to end, use `epr-consulting/dev-tools` (`task control-image`, or `task up -- --control-image <checkout|ref|digest>`). Each directory's README names its smoke test.

## Careful

- **Tools, never content.** No lab questions, answers, solutions, private artifacts or grading logic in an image or here. The platform delivers them at run time.
- Deployments pin the manifest **digest**, never a tag. Pin downloads by checksum and don't loosen them to make a build pass.
- `mls-hidden-test` and `mls-bash` are mode 0711 on purpose: the learner can run them but not read them. Keep that.
- Dependabot PRs update base images and actions; review them like any change.

## Team rules

- **Branches.** Work on a branch cut from `origin/main` without upstream tracking: `git switch --no-track -c fix/short-name origin/main`. Never commit to `main`. When another agent or session may use the same checkout, use a `git worktree` instead of switching its branch.
- **Pull requests.** Title `type(scope): summary` with `feat`, `fix`, `docs`, `test`, `chore`, `perf`, `security` or `refactor`. Labels: one `type:*`, one `priority:P0` to `P2`, one `track:*`. Don't merge your own PR: the owner or product owner squash-merges once CI is green (for now). Cite another repository's issue as `epr-consulting/<repo>#<n>`.
- **Decisions.** Spending, accounts and scope questions belong to the owner or the product owner: put the options and your recommendation on the issue and ask there. Don't decide them yourself.
