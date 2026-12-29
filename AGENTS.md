# AGENTS.md

Instructions for coding agents working in this repository. Humans are welcome to read it too.

## What this is
A course on Kubernetes 1.38. Each folder in `lessons/` has a chapter (`README.md`), its `manifests/`
and a `verify.sh` that proves the chapter's claims on a local kind cluster.

## Commands
- Create the cluster: `bash cluster/up.sh`. Remove it: `bash cluster/down.sh`
- Check one lesson: `bash lessons/04-deployments/verify.sh`
- Follow a chapter's commands in order: `python3 scripts/replay.py lessons/04-deployments/README.md | bash`
- Check all lessons: `bash scripts/verify_all.sh`
- Grade the capstone: `bash capstone/check.sh solution`
- Check links and structure: `python3 scripts/check_repo.py`
- Rebuild the glossary after editing a word table: `python3 scripts/build_glossary.py`

## Conventions
- Follow [CONTRIBUTING.md](CONTRIBUTING.md). Lesson 04 is the reference.
- Versions live in `cluster/versions.env` and `.devcontainer/devcontainer.json`.
- `verify.sh` uses `scripts/lib.sh`, works in its own namespace and leaves the cluster as it found it.

## Boundaries
- Run commands only against the course cluster (`kind-ferry`). Check `kubectl config current-context`.
- Never create cloud resources unless the user asks for it. Only lesson 24 uses a cloud.
- Never commit kubeconfig files, keys or tokens.
- All scenario data is fictional. Keep it that way.
