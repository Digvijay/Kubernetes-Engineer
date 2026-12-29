# Contributing

Corrections, clearer explanations and new exercises are all welcome.

## Propose a change

1. For a typo or a small fix, open a pull request directly. For anything larger, open an issue first, so
   nobody writes a lesson that does not fit.
2. Fork the repository, open it in its dev container and make the change on a branch.
3. Run the checks under [Check your change](#check-your-change).
4. Open a pull request that says what changes and why.

Found something wrong but have no time to fix it? An issue with the lesson, the command and what you saw
is just as useful. Report security problems privately, as described in [SECURITY.md](SECURITY.md).

Everyone follows the [code of conduct](CODE_OF_CONDUCT.md). By contributing, you agree that your work is
published under the [MIT license](LICENSE).

## Lesson layout

```
lessons/NN-short-name/
  README.md     the chapter: teaches the topic on its own
  manifests/    the YAML the chapter uses, plus the file for the exercise
  verify.sh     runs the lesson in its own namespace and checks the chapter's claims
  images/       diagrams, with their specs in images/src/
```

[Lesson 04](lessons/04-deployments/README.md) is the reference. Read it before writing.

## Two readers, one chapter

Every chapter must work for someone who has never used Kubernetes **and** for an experienced engineer
who wants depth. Someone reading only the README, without running anything, should understand the topic.

1. **Header:** navigation, time, where it runs, prerequisites, what you can do afterwards.
2. **In plain words:** 120 to 200 words, one original everyday analogy, no code, no jargon.
3. **Words you will meet:** the chapter's new terms, one sentence each.
4. **The problem:** a concrete situation that shows why the topic exists. No invented drama.
5. **How it works:** from first principles, in prose, with the actual YAML, commands and output.
6. **Something that surprises:** at least one real failure or measurement you captured, and its cause.
7. **Design guidance:** what to do, why, and when another approach is better.
8. **Common mistakes:** symptom, likely cause, fix. Prefer mistakes you reproduced.
9. **Break it, then fix it:** an exercise with a collapsed hint and a collapsed solution.
10. **The story so far:** what the booking service can now do, and what is still missing.
11. **Trade-offs,** **Check yourself** (4 to 6 questions with collapsed answers), **Key points**,
    **Clean up**, **Read more**.

Expect 2,500 to 4,500 words. Cut anything that does not help the reader.

## Rules

- Output in a chapter is real, from the course cluster. Trim it, never invent it.
- Plain language. Define a term at first use. British spelling. No em-dashes.
- Original text only.
- Say which release a feature needs and whether it is alpha, beta or stable.
- Do not use removed or deprecated APIs. Link to kubernetes.io for reference detail.
- Use the ferry booking app in `app/`. All data is fictional.
- Pin versions of anything you install, and install it from its official source.
- Avoid Docker Hub, which limits anonymous downloads. For a small helper Pod use
  `registry.k8s.io/e2e-test-images/busybox:1.37.0-1`.
- Call scripts with `bash`, so they work without the executable bit.

## Diagrams

Diagrams are JSON specs rendered with the `scenario-diagrams` agent skill (theme `nocturne`). In a
numbered flow every step has a number, and alternative endings share one. Embed the PNG with
descriptive alt text. Commit the spec, the SVG and the PNG. Without the skill, describe the picture you
need in your pull request and a maintainer will draw it.

## Check your change

```bash
bash lessons/NN-short-name/verify.sh
python3 scripts/replay.py lessons/NN-short-name/README.md | bash
python3 scripts/check_repo.py
```

Do not skip the second command. It runs the chapter's own commands in the reader's order. A passing
`verify.sh` has its own steps and waits, so it does not notice a missing `kubectl apply` or a command that
comes too early. Compare what you see with the output in the chapter.
