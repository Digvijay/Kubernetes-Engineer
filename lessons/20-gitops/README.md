# 20. GitOps: let the cluster follow Git

[Previous: Helm and Kustomize](../19-helm-kustomize/README.md) | [Course home](../../README.md) | [Next: Upgrades and maintenance](../21-upgrades-maintenance/README.md)

**Time:** 90 to 120 minutes | **Runs on:** the course cluster, about 220 MB of extra memory, no external account | **You need:** lessons 04 and 19, and basic Git

**After this lesson you can** explain why a cluster should fetch its own configuration, install Argo CD
and start everything from one file, release, promote and roll back with nothing but Git, see and correct
drift, and name the drift that the tool does **not** see.

## In plain words

After closing time, a team walks through a supermarket with the official shelf plan. The plan says which
product stands where, and how many. All day customers have moved things. A jar of olives stands between
the cereals? It goes back. Three packets of tea are missing? They are filled up. A stack of tins that
the plan does not know any more? Into the trolley.

If the manager wants a different shop, she does not push shelves around. She changes the plan. The night
team does the rest, and the plan shows who changed what, and when. If the new layout was a mistake, she
goes back to the previous plan.

The team has a blind spot. It checks what the plan *mentions*. If somebody has stuck a handwritten note
on a shelf, "tea now half price", and the plan says nothing about notes, the team walks past it.

GitOps works like this. The plan is a Git repository, and the night team is a program in your cluster
that never goes home. You will also find the handwritten note.

## Words you will meet

| Word | Meaning |
|---|---|
| GitOps | Git holds the desired state; a program in the cluster makes reality match it |
| Push delivery | A pipeline or a person outside the cluster sends the changes in |
| Pull delivery | A program inside the cluster fetches the changes |
| Drift | A difference between Git and the cluster |
| Sync | Applying what Git says |
| Prune | Deleting an object that is no longer in Git |
| Self-heal | Undoing a change that somebody made in the cluster by hand |
| Application | The Argo CD object that says: this folder in Git belongs in that namespace |
| Bootstrap | The first step by hand, after which everything comes from Git |

## The problem

After lesson 19 the ferry company has tidy files. A release still works like this: somebody opens a
terminal, checks that it points to the right cluster, and runs `kubectl apply`. Consider what that
needs, and what it leaves behind.

- That person, or the pipeline that replaces them, holds a key that can change production. The key lives
  outside the cluster, and whoever steals it owns the cluster.
- Nobody knows whether the cluster still looks like the files. `kubectl apply` corrects things at the
  moment it runs and never again.
- `kubectl apply` does not delete. What you remove from the files stays in the cluster.
- "What was running last Tuesday, and who changed it?" has no answer.

## How it works: pull instead of push

![Numbered steps. 1: you push a change to the Git repository. 2: Argo CD inside the cluster fetches it. 3: it compares Git with the cluster. 4: if they differ, it corrects the cluster; if they are the same, there is nothing to do. A change by hand in the cluster is drift, which step 3 finds.](images/loop.png)

| | Push: a pipeline runs `kubectl apply` | Pull: a program in the cluster fetches |
|---|---|---|
| Who holds the key to the cluster | The pipeline, outside | Nobody outside |
| When the state is checked | Once, at each release | All the time |
| Removed files | Stay in the cluster | Are deleted, if you allow it |
| Going back | Run an older pipeline and hope | `git revert` |
| A new cluster | Run every pipeline again | Point it at the repository |

The pipeline does not disappear. It still builds and tests the image. Its last act is now a commit to a
repository instead of a command to a cluster.

This is lesson 04's idea of reconciliation, one level higher. A Deployment compares its Pods with a
number. A GitOps tool compares a cluster with a repository.

The two well-known tools are **Argo CD** and **Flux**. Both are projects of the Cloud Native Computing
Foundation, and both do what this lesson describes. We use Argo CD 3.6.7. Its documentation lists
Kubernetes 1.34 to 1.37 as tested with 3.6, and 1.38 not yet. Everything in this lesson worked for us on
1.38, but for production you should wait until the versions officially match.

## Setting it up

### Argo CD, the small edition

Argo CD offers a "core" installation without web interface, user accounts and API server. You control it
with `kubectl`, which suits us well:

```bash
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f https://raw.githubusercontent.com/argoproj/argo-cd/v3.6.7/manifests/core-install.yaml
kubectl rollout status -n argocd statefulset/argocd-application-controller
```

`--server-side` is necessary, because one of its definitions is too large for an ordinary
`kubectl apply`. Four Pods start. Together they use about 210 MB, more than half of it in the controller
that does the comparing.

### A Git server in the cluster

Normally the repository is at GitHub, Azure DevOps or a similar service. To keep this lesson free of
accounts, we run a [small Git server](manifests/git-server.yaml) in the cluster. It has no passwords and
forgets everything when its Pod is replaced, so it is fit for a course and nothing else.

```bash
course=$PWD                                # the course folder, needed again later
cd "$course/lessons/20-gitops/manifests"
kubectl apply -f git-server.yaml
kubectl rollout status -n ferry-git deployment/git
kubectl port-forward -n ferry-git service/git 9418 >/dev/null &
sleep 3
```

Now turn the folder [repo](manifests/repo/) into a repository of its own, outside the course files, and
push it:

```bash
cp -r repo ~/ferry-config
git -C ~/ferry-config init --initial-branch=main
git -C ~/ferry-config config user.name "Ana"
git -C ~/ferry-config config user.email "ana@ferry.example"
git -C ~/ferry-config add .
git -C ~/ferry-config commit -m "Describe the booking service"
git -C ~/ferry-config remote add origin git://localhost:9418/ferry.git
git -C ~/ferry-config push -u origin main
```

It contains the base and the overlays from lesson 19, and one new folder:

```text
applications/
  booking-test.yaml            which folder belongs in which namespace
  booking-production.yaml
booking/
  base/
  overlays/test/
  overlays/production/
```

### One file starts everything

An **Application** connects a folder in Git to a namespace. This is the heart of
`booking-production.yaml`:

```yaml
spec:
  project: ferry
  source:
    repoURL: git://git.ferry-git.svc:9418/ferry.git
    targetRevision: main                      # a branch, a tag or a commit
    path: booking/overlays/production
  destination:
    server: https://kubernetes.default.svc    # this cluster
    namespace: lesson-20-production
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
```

Who creates the Applications? You could apply them by hand, but then they are not in Git's care.
Instead, one **root application** points to the folder that contains the others. Only
[bootstrap.yaml](manifests/bootstrap.yaml) is applied by hand, once in the life of a cluster:

```bash
kubectl create namespace lesson-20-test
kubectl create namespace lesson-20-production
kubectl apply -f bootstrap.yaml
timeout 30 kubectl get applications -n argocd --watch
```

The list grows while things happen, and stops after 30 seconds. The last lines should say:

```text
NAME                 SYNC STATUS   HEALTH STATUS
booking-production   Synced        Healthy
booking-test         Synced        Healthy
ferry                Synced        Healthy
```

Six seconds after we applied that file, both environments were running. If the cluster burns down, the
same file and the same repository build a new one.

The file also creates two **projects**. A project limits what its applications may do: from which
repositories, into which namespaces. The project `ferry` may only write to our two namespaces, and
`bootstrap` may only create Applications. Argo CD itself is allowed to do nearly everything in the
cluster, so these limits matter.

## Releasing with Git

Production runs v1 and test runs v2. The test went well, so v2 should be **promoted** to production.
That is a change of one line:

```bash
cd ~/ferry-config
sed -i 's/newTag: v1/newTag: v2/' booking/overlays/production/kustomization.yaml
git commit -am "Promote v2 to production" && git push
```

No `kubectl`, no key to the cluster. In a real team this is a pull request: a colleague reads the one
line, approves it, and the history shows both names.

Then you wait. We measured three pushes without helping: 143, 254 and 242 seconds until production had
changed. Argo CD asks the repository about every two to three minutes by default, and remembers the
answer for a while. You can ask it to look now:

```bash
refresh() { kubectl annotate applications -n argocd --all argocd.argoproj.io/refresh=normal --overwrite; }
refresh
sleep 20
kubectl get deployment booking -n lesson-20-production -o wide
```

In the full installation, the Git service can call Argo CD after each push with a **webhook**, which
removes the wait.

### Two words, two questions

`kubectl get applications` shows two states, and people mix them up. Release version v3, which does not
exist:

```bash
sed -i 's/newTag: v2/newTag: v3/' booking/overlays/production/kustomization.yaml
git commit -am "Release v3" && git push && refresh
sleep 20
kubectl get application booking-production -n argocd
kubectl get pods -n lesson-20-production
```

```text
NAME                 SYNC STATUS   HEALTH STATUS
booking-production   Synced        Progressing
```

- **Sync status** answers: does the cluster contain what Git says? It does. Git asks for v3, and the
  Deployment asks for v3.
- **Health status** answers: does it work? It does not. The new Pod is in `ErrImagePull`.

`Synced` is not success. If you connect alerts to Argo CD, watch the health. Three old Pods were still
serving, thanks to the rolling update from lesson 04.

### Rolling back

Old habits die hard, so try `kubectl rollout undo` first and look at the image every second:

```bash
kubectl rollout undo -n lesson-20-production deployment/booking
for i in 1 2 3 4 5; do
  echo "$(date +%T) $(kubectl get deployment booking -n lesson-20-production -o jsonpath='{.spec.template.spec.containers[0].image}')"
  sleep 1
done
```

```text
13:02:12 ferry/booking:v2
13:02:14 ferry/booking:v3
```

It lasted about two seconds. Self-heal saw a cluster that did not match Git, and put the broken version
back. It did its job: Git still said v3. The only rollback that counts is in Git:

```bash
git revert --no-edit HEAD && git push && refresh
sleep 10
kubectl get application booking-production -n argocd
git --no-pager log --oneline -2
```

For us it was `Synced` and `Healthy` after one second. The history now reads like a logbook:

```text
1f8865e Revert "Release v3"
c64f821 Release v3
```

## Drift

Our two Applications differ in one word. Test has `selfHeal: false`, production has `selfHeal: true`.
Scale both by hand:

```bash
kubectl scale -n lesson-20-test deployment/booking --replicas=4
kubectl scale -n lesson-20-production deployment/booking --replicas=1
sleep 15
kubectl get applications -n argocd
```

In **test**, the four copies stay for now, and the status changes to `OutOfSync`. The drift is reported,
and a person can decide. To see which object is meant:

```bash
kubectl get application booking-test -n argocd -o json | jq -r '.status.resources[] | select(.status != "Synced") | [.kind, .name, .status] | @tsv'
```

```text
Deployment   booking   OutOfSync
```

Do not mistake this for permission to keep changes made by hand. Without self-heal, Argo CD still syncs
an application **once for every new commit**, even a commit that only touches another folder. After our
commits for production, the next refresh quietly set test back to one copy.

In **production** we watched the desired and the ready count:

```text
12:55:11 1/3
12:55:12 3/1
12:55:19 3/2
12:55:21 3/3
```

The order was corrected after about one second. But look at the second number. Two Pods had already been
stopped, and it took nine seconds until all three were ready again. **Self-heal repairs. It does not
prevent.** We also deleted the Service, and it was back a second later, but for that second customers
had none.

### The drift that nobody reported

Now make three more changes in production by hand:

```bash
kubectl set env -n lesson-20-production deployment/booking DEBUG=true
kubectl patch -n lesson-20-production deployment booking \
  -p '{"spec":{"template":{"spec":{"nodeSelector":{"kubernetes.io/os":"linux"}}}}}'
kubectl run -n lesson-20-production stranger --image=ferry/booking:v1
sleep 30
kubectl get application booking-production -n argocd
kubectl get pods -n lesson-20-production
```

```text
NAME                 SYNC STATUS   HEALTH STATUS
booking-production   Synced        Healthy
```

`Synced` and `Healthy`. All Pods were replaced and now run with a debug switch that is not in Git, next
to a Pod that nobody ordered. We refreshed. We asked for a hard refresh. We changed the image by hand,
which was corrected at once, and `DEBUG=true` survived even that.

This is the handwritten note on the shelf. By default Argo CD compares **the fields that Git
describes**. It must be like this, because Kubernetes and its controllers fill in many fields that are
not in your files, such as default values, and without this rule every application would be out of sync
for ever. Our files say nothing about `env` or `nodeSelector`, so there is nothing to compare. And an
object that was never in Git belongs to no application.

What follows from this:

- `Synced` means "everything in Git is in the cluster", not "the cluster contains only what is in Git".
- **Take away write access.** If people have only read access in production (lesson 14), there is no
  drift to find. This is the real protection, and GitOps makes it possible, because nobody needs write
  access for a release any more.
- Strange objects can be reported. With `orphanedResources: {warn: true}` in the project, we got
  `Application has 2 orphaned resources`.
- For changes that must not go unseen, use the audit log of the API server.

## Prune, and its safety catch

Delete a file from the repository, and with `prune: true` the object goes too. We removed the disruption
budget and it disappeared from the cluster. The old ConfigMaps from lesson 19, with their changing
names, are cleaned up in the same way.

This is powerful, and frightening. What if somebody empties the folder by mistake? We did it:

```text
SyncError: Skipping sync attempt to [3a94aac1...]: auto-sync will wipe out all resources
```

All Pods were still there. Argo CD refuses an automatic sync that would delete *everything* in an
application. It does not protect you from deleting everything but one, so review such commits carefully.
For single objects that must never be pruned, such as a volume claim, set the annotation
`argocd.argoproj.io/sync-options: Prune=false`.

Deleting an **Application** has a trap of its own. We removed `booking-test.yaml` from Git: the
Application disappeared, and its Pods kept running without an owner. With the finalizer
`resources-finalizer.argocd.argoproj.io` on the Application, the same deletion removed the Deployment
and the Service as well. Both behaviours are useful. Know which one you have before you tidy up.

## When things fail

We broke each part on purpose:

| What fails | What happens to the app | What happens to GitOps |
|---|---|---|
| A file in Git is not valid | Keeps running | `ComparisonError`, no release, **and no self-heal** |
| The Git server is gone | Keeps running | After about a minute `Unknown`; corrections become unreliable |
| Argo CD is stopped | Keeps running | No releases, no corrections, and the status still says `Synced`, because nobody updates it |

The middle column is good news: GitOps is not in the path of your customers. The first row holds bad
news too. We added a typing error to production's file:

```text
ComparisonError: Failed to load target state: failed to generate manifest for source 1 of 1: ... `kustomize build
<path to cached source>/booking/overlays/production` failed exit status 1: Error: invalid Kustomization: yaml: line 14: ...
```

Then we scaled production to one copy by hand. This time nothing corrected it. Without a readable plan,
the night team cannot work. So a typing error does not stop the app, but it silently switches off the
protection. Check every commit in a pipeline by rendering all overlays (lesson 19), and alert on
applications that are not `Synced`.

## Secrets

Everything is in Git, so where do passwords go? Not into Git as they are. A Secret is only encoded, not
encrypted (lesson 06), and Git never forgets: a deleted password is still in the history. If it happens,
change the password; removing the file is not enough.

| Approach | What is in Git | Consider |
|---|---|---|
| External Secrets Operator, or the Secrets Store CSI driver | A reference to an entry in a key vault | Needs a vault; best choice in a cloud |
| Sealed Secrets | An encrypted Secret that only this cluster can open | Back up the cluster's key, or you lose them all |
| SOPS | Encrypted values; the tool decrypts them during the sync | Built into Flux, needs a plugin in Argo CD |

Argo CD's own documentation recommends the first two kinds, where the secret is created in the cluster
and Argo CD never sees it.

## Promotion between environments

- **One folder per environment, one branch.** This is what we did. The difference between test and
  production is visible at any time, and a promotion is a small commit.
- **Avoid a branch per environment.** Branches drift apart, and a merge brings along changes that were
  not meant for production.
- **Promote what you tested.** Use the same image in both places, ideally by digest. Never build it
  again for production.
- **Separate code and configuration.** Keep the application's source in one repository and this
  configuration in another. Otherwise a pipeline that commits a new version starts itself again.
- **Protect the branch.** Whoever can push to `main` can now change production. Require a review, and
  protect the folder of production more strictly than the one of test.

## Design guidance

- **Start with drift reported, not corrected.** Look at what turns up in the first weeks, move it into
  Git, then switch on self-heal.
- **Leave out what somebody else owns.** If an autoscaler sets the number of copies, `replicas` does not
  belong in Git, or the two will fight. Best leave it out from the start. When we removed the line from
  a running application, Argo CD set the count from three to **one** within three seconds. Lesson 13
  explains why. Its `kubectl apply edit-last-applied` step, done before the commit, kept all three here
  as well.
- **Small projects.** One per team, with only its own repositories and namespaces.
- **Pin what you install,** including Argo CD itself.
- **Plan for the emergency.** Decide now who may switch off self-heal at night, and how. Because our
  Applications are in Git too, that is a commit as well.

### When GitOps is the wrong choice

For one person with one cluster and one app, `kubectl apply -k` from a pipeline is easier. GitOps is
also a poor place for things that end, such as one-off jobs, and for clusters that live only for the
length of a test. It begins to pay when several people, several environments or an auditor are involved.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Your fix by hand disappears after seconds | Self-heal | Make the change in Git |
| You pushed, and nothing happens | It was not fetched yet | Wait a few minutes, refresh, or set up a webhook |
| `Synced`, but the app is down | Sync is not health | Look at the health status and the Pods |
| `Unknown` with `ComparisonError` | Invalid file, wrong branch or unreachable repository | Read `.status.conditions` |
| `do not match any of the allowed destinations` | The project forbids the namespace | Correct the destination, or extend the project after a review |
| Always `OutOfSync`, though nobody touched it | A controller changes a field that is also in Git | Remove the field from Git, or tell Argo CD to ignore it |
| `project default which does not exist` | The core installation does not create it | Create your own projects, as here |

## Break it, then fix it

Somebody wants a spare copy of the booking service:

```bash
cd "$course/lessons/20-gitops/manifests"
kubectl apply -f broken.yaml
sleep 10
kubectl get application booking-spare -n argocd
```

It stays `Unknown`, and no Pod appears. There are two faults. Find the reasons in the status of the
Application, and correct them with `kubectl patch` or by editing the file. The copy should run in
`lesson-20-test`.

<details>
<summary>Hint</summary>

```bash
kubectl get application booking-spare -n argocd -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}'
```

After you correct the first fault, ask again. When both are corrected it prints nothing. Then ask the
same question about `booking-test`.

</details>

<details>
<summary>Solution</summary>

```text
InvalidSpecError: application destination server 'https://kubernetes.default.svc' and namespace 'default' do not match any of the allowed destinations in project 'ferry'
```

The project does its job: it protects a namespace that does not belong to the ferry team. Do not extend
the project. Change the destination:

```bash
kubectl patch application booking-spare -n argocd --type merge \
  -p '{"spec":{"destination":{"namespace":"lesson-20-test"}}}'
sleep 10
kubectl get application booking-spare -n argocd -o jsonpath='{.status.conditions[*].message}'
```

```text
ComparisonError: ... unable to resolve 'master' to a commit SHA: revision not found
```

The branch is called `main`:

```bash
kubectl patch application booking-spare -n argocd --type merge -p '{"spec":{"source":{"targetRevision":"main"}}}'
sleep 15
kubectl get applications -n argocd
kubectl get application booking-test -n argocd -o jsonpath='{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}'
```

The spare is `Synced` and `Healthy`. Look at its neighbour:

```text
SharedResourceWarning: Deployment/booking is part of applications argocd/booking-test and booking-spare
```

Both applications describe a Deployment called `booking` in the same namespace, and the spare has
overwritten the test system with v1. Correct YAML can still be a bad idea. Remove the spare, and check
what is left:

```bash
kubectl delete application booking-spare -n argocd
sleep 10
kubectl get application booking-test -n argocd
kubectl get deployment booking -n lesson-20-test -o wide
```

The spare is gone, but the test system is still `OutOfSync` and still runs v1. It has no self-heal, so
it is repaired only when Argo CD meets a commit that it has not yet applied to this application. If
there is one, a refresh is enough. If not, even a hard refresh changed nothing in all of our attempts.
Do not wait for luck, ask for a sync:

```bash
kubectl patch application booking-test -n argocd --type merge -p '{"operation":{"sync":{"prune":true}}}'
sleep 15
kubectl get application booking-test -n argocd
kubectl get deployment booking -n lesson-20-test -o wide
```

Now it is `Synced` with v2. A real second copy needs its own namespace, or a `namePrefix`.

</details>

## The story so far

The booking service is released by a commit, promoted by a commit and rolled back by a commit. Nobody
needs the keys to production for that, and the cluster repairs what Git describes. The cluster itself
also grows old: Kubernetes publishes a new version three times a year. Lesson 21 replaces the machine
while the ferry keeps sailing.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Pull delivery | No keys outside, constant comparison | One more system that you must run and update |
| Self-heal | Production looks like Git | Quick repairs by hand no longer work |
| Prune | Nothing is left behind | A mistake in Git deletes objects |
| Root application | A cluster from one file | One wrong commit reaches everything |
| One repository for all | Everything in one place | Permissions are harder to separate |

## Check yourself

**1. An application is `Synced` and the website is down. How can that be?**

<details>
<summary>Answer</summary>

Sync only compares Git with the objects in the cluster. If Git asks for an image that does not exist,
the Deployment asks for it too, so they match. Look at the health status.

</details>

**2. You run `kubectl rollout undo` during an outage, and two seconds later the broken version is back.
Why, and what do you do?**

<details>
<summary>Answer</summary>

Self-heal restores what Git says, and Git still contains the broken version. Run `git revert`, push, and
refresh.

</details>

**3. Somebody added an environment variable to a Deployment by hand. Argo CD says `Synced`. Is it
broken?**

<details>
<summary>Answer</summary>

No. By default it compares the fields that Git describes, and your file does not mention that variable.
The best protection is that nobody has write access by hand.

</details>

**4. A colleague commits a file with invalid YAML. What still works, and what does not?**

<details>
<summary>Answer</summary>

The app keeps running unchanged. Releases stop, and so does self-heal for that application, because
there is no valid desired state to compare with.

</details>

**5. Why is a folder per environment better than a branch per environment?**

<details>
<summary>Answer</summary>

You can see the differences side by side, and a promotion changes only the lines that you mean. A merge
between branches also carries every other difference along.

</details>

## Key points

- Git says what should run. The cluster fetches it, and nobody outside needs a key.
- Synced and healthy are different questions.
- Roll back with `git revert`. Changes by hand do not last.
- Self-heal repairs afterwards, and only what Git describes. Take away write access as well.
- An invalid file does not stop your app, but it stops the protection.
- Never put a readable secret in Git.

## Clean up

In the terminal that you used for the lesson:

```bash
cd "$course"
kill %1                    # stops the port-forward
kubectl delete applications -n argocd --all
kubectl delete namespace lesson-20-test lesson-20-production ferry-git argocd
kubectl delete crd applications.argoproj.io applicationsets.argoproj.io appprojects.argoproj.io
kubectl delete clusterrole,clusterrolebinding argocd-application-controller
rm -rf ~/ferry-config
```

To check everything in this lesson automatically: `bash lessons/20-gitops/verify.sh`. It installs Argo
CD and removes it again, so clean up first.

## Read more

- [Argo CD: automated sync](https://argo-cd.readthedocs.io/en/stable/user-guide/auto_sync/)
- [Argo CD: core installation](https://argo-cd.readthedocs.io/en/stable/operator-manual/core/)
- [Argo CD: secret management](https://argo-cd.readthedocs.io/en/stable/operator-manual/secret-management/)
- [Flux documentation](https://fluxcd.io/flux/)
- [OpenGitOps principles](https://opengitops.dev/)
- [Declarative management of Kubernetes objects](https://kubernetes.io/docs/tasks/manage-kubernetes-objects/declarative-config/)
