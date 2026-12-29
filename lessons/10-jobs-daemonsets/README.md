# 10. Jobs, CronJobs and DaemonSets: work that ends, work that repeats, work on every machine

[Previous: Storage and StatefulSets](../09-storage-stateful/README.md) | [Course home](../../README.md) | [Next: Gateway API](../11-gateway-api/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 and 08

**After this lesson you can** run a batch of work to completion, decide what should happen when part of it
fails, run it on a schedule without two copies getting in each other's way, know what a paused schedule does when
you resume it, and put one Pod on every machine.

## In plain words

Think about an orchard in autumn.

Some work has an end. Forty apple trees are ready to be picked. Two pickers work through them, tree by tree, and when
the last one is empty, they go home. Nobody hires them again because they left: leaving was the point. If a basket tips
over, they pick that tree once more. If a tree is dead, trying again is pointless, and a good instruction says so.

Some work comes back. Every Tuesday at six, a lorry collects the crates. If last week's lorry still blocks the gate, the
farmer needs a rule: let the new one wait, skip this week, or send the old one away.

And some things belong to the land. Every field has one frost alarm. Nobody decides how many alarms to buy. There is one
per field, and when the farmer adds a field, it gets one too.

A Deployment, which keeps a fixed number of copies running for ever, fits none of these. Kubernetes has a separate
tool for each: the **Job**, the **CronJob** and the **DaemonSet**.

## Words you will meet

| Word | Meaning |
|---|---|
| Job | Runs Pods until a given amount of work has succeeded, and then stops |
| Completion | One Pod that ended successfully |
| Index | The number that tells a Pod which part of the work is its own |
| Exit code | The number a program returns when it ends. 0 means success |
| CronJob | Creates a Job at the times you give |
| DaemonSet | Runs one Pod on every machine that qualifies |
| Taint and toleration | A mark that keeps Pods away from a machine, and a Pod's permission to ignore it |
| Cordon | To close a machine for new Pods, for example before maintenance |
| Idempotent | Safe to do twice: the second time changes nothing |

## The problem

Every night the ferry company prints tickets in batches. If you put that program in a Deployment, it prints the
tickets, ends successfully, and Kubernetes, seeing a copy missing, starts it again. And again. A Deployment has no
idea what "finished" means.

A bare Pod has the opposite problem. If its machine fails halfway, the work is lost and nobody notices until the
morning.

## How it works

The booking image has a second mode for this lesson. `booking worker` processes one batch and exits. It reads the
batch number from `BATCH` and the duration from `WORK_SECONDS`, and with `FAIL=true` it ends with exit code 1.

[manifests/tickets.yaml](manifests/tickets.yaml) processes six batches, two at a time:

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: tickets
spec:
  completions: 6                 # six successful Pods, then we are done
  parallelism: 2                 # at most two at the same time
  completionMode: Indexed        # each one gets a number, 0 to 5
  backoffLimit: 4
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: worker
          image: ferry/booking:v1
          args: ["worker"]
          env:
            - name: BATCH
              valueFrom:
                fieldRef:
                  fieldPath: metadata.labels['batch.kubernetes.io/job-completion-index']
```

`Indexed` is what lets the Pods share the work without talking to each other. Each gets its number as a label, and
the file passes it on as `BATCH`. (Kubernetes also sets a variable called `JOB_COMPLETION_INDEX` in every container.)

```bash
kubectl create namespace lesson-10
kubectl config set-context --current --namespace lesson-10
kubectl apply -f lessons/10-jobs-daemonsets/manifests/tickets.yaml
kubectl wait --for=condition=Complete job/tickets --timeout=100s
kubectl get job,pods
```

```text
NAME                STATUS     COMPLETIONS   DURATION   AGE
job.batch/tickets   Complete   6/6           30s        30s

NAME                  READY   STATUS      RESTARTS   AGE
pod/tickets-0-cfmkk   0/1     Completed   0          30s
pod/tickets-1-tj2qb   0/1     Completed   0          30s
pod/tickets-2-cjqwp   0/1     Completed   0          18s
pod/tickets-3-br8w9   0/1     Completed   0          18s
pod/tickets-4-2sdns   0/1     Completed   0          9s
pod/tickets-5-lfhlr   0/1     Completed   0          9s
```

The ages show the pairs. The Pods are finished but not deleted, so that you can still read their logs. Each batch is
five seconds of work, three rounds should take 15, and the Job took 30. Creating a Pod and recording its end cost
several seconds per round. **Do not make batches tiny:** a thousand Pods with one second of work each spend most of
their time arriving and leaving.

A Job accepts only two restart policies: `Never` (a failure makes a new Pod) and `OnFailure` (the container is
restarted in the same Pod). The difference looks small. It is not, as you will see.

### The same batch, twice

Run the Job again, and delete the Pod of batch 1 while it is working, as the loss of a machine would:

```bash
kubectl delete job tickets
kubectl apply -f lessons/10-jobs-daemonsets/manifests/tickets.yaml
kubectl wait --for=condition=Ready pod -l batch.kubernetes.io/job-completion-index=1 --timeout=30s
kubectl logs -l batch.kubernetes.io/job-completion-index=1
kubectl delete pod -l batch.kubernetes.io/job-completion-index=1
sleep 15; kubectl get job tickets -o jsonpath='failed: {.status.failed}{"\n"}'
kubectl get pods -L batch.kubernetes.io/job-completion-index
```

The log of the first Pod said that the work had begun:

```text
{"msg":"batch started","batch":"1"}
```

About ten seconds later, a new Pod took over:

```text
failed: 1
NAME              READY   STATUS      RESTARTS   AGE   JOB-COMPLETION-INDEX
tickets-0-7dnkz   0/1     Completed   0          18s   0
tickets-1-6djft   0/1     Completed   0          9s    1
tickets-2-j9xnj   0/1     Completed   0          9s    2
tickets-3-2wtfl   1/1     Running     0          1s    3
tickets-4-rtmnr   1/1     Running     0          1s    4
```

The new Pod with index 1 started batch 1 **from the beginning**. If the first had already printed half the tickets,
those are printed again. Kubernetes promises that the work gets done. It does not promise that it is done once. So write
each result under a name that depends on the batch, or check first what already exists. Then a repeat is harmless.

## When work fails

![A Job starts a Pod for a piece of work. The Pod ends. If it succeeded, the piece is counted, and the Job is complete when enough pieces are. If it failed, the rules decide: try again after a longer wait, give up on this piece only, or fail the whole Job at once.](images/job-decisions.png)

[manifests/failing.yaml](manifests/failing.yaml) always fails, and has `backoffLimit: 3`:

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/failing.yaml
kubectl wait --for=condition=Failed job/failing --timeout=150s
kubectl get pods -l batch.kubernetes.io/job-name=failing --sort-by=.metadata.creationTimestamp \
  -o custom-columns='POD:.metadata.name,STARTED:.status.startTime,PHASE:.status.phase'
kubectl get job failing -o jsonpath='{.status.conditions[-1].reason}: {.status.conditions[-1].message}{"\n"}'
```

```text
POD             STARTED                PHASE
failing-5ln9j   2026-12-29T14:44:20Z   Failed
failing-4tcxk   2026-12-29T14:44:31Z   Failed
failing-2mst5   2026-12-29T14:44:51Z   Failed
failing-222jk   2026-12-29T14:45:31Z   Failed
```

Three retries make four Pods. The waits grow: about 10, 20 and 40 seconds. That is kind to a database that is just
restarting. After about 75 seconds the Job gave up:

```text
BackoffLimitExceeded: Job has reached the specified backoff limit
```

The default limit is 6. The waits double each time up to ten minutes, so with the default a hopeless Job needs more
than ten minutes to admit it.

### Something that surprises: the evidence is gone

Change one word in that file, `restartPolicy: OnFailure`, and run it again under another name:

```bash
sed 's/restartPolicy: Never/restartPolicy: OnFailure/; s/name: failing/name: failing2/' \
  lessons/10-jobs-daemonsets/manifests/failing.yaml | kubectl apply -f -
kubectl wait --for=condition=Failed job/failing2 --timeout=150s; sleep 5
kubectl get pods -l batch.kubernetes.io/job-name=failing2
kubectl logs job/failing2
```

```text
No resources found in lesson-10 namespace.
error: timed out waiting for the condition
```

With `OnFailure` there is only one Pod, whose container is restarted in place. When the limit is reached, the Job is
marked as failed **and its still active Pod is deleted**, together with the log that would have told you why. The
event list of the Job (`kubectl describe job failing2`) confirms it with a line such as `Deleted pod: failing2-7dzhh`.

With `Never`, all four failed Pods stay, each with its own log. So prefer `Never`, unless something collects your logs
before the Pod is gone (lesson 17).

### Not every failure deserves another try

If a file is damaged, it is still damaged in 40 seconds. If a machine was shut down for maintenance, the program did
nothing wrong. A **Pod failure policy** (stable since v1.31) tells these apart. From
[manifests/give-up-early.yaml](manifests/give-up-early.yaml):

```yaml
podFailurePolicy:
  rules:
    - action: Ignore                      # the cluster removed the Pod: do not count it
      onPodConditions:
        - type: DisruptionTarget
    - action: FailJob                     # our program says the data is wrong: stop now
      onExitCodes:
        containerName: worker
        operator: In
        values: [1]
```

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/give-up-early.yaml
kubectl wait --for=condition=Failed job/give-up-early --timeout=60s
kubectl get pods -l batch.kubernetes.io/job-name=give-up-early
kubectl get job give-up-early -o jsonpath='{.status.conditions[-1].reason}: {.status.conditions[-1].message}{"\n"}'
```

```text
PodFailurePolicy: Container worker for pod lesson-10/give-up-early-69srk failed with exit code 1 matching
FailJob rule at index 1
```

One Pod and a few seconds, instead of four Pods and 75 seconds. It works only if your program uses its exit codes with care: one
number for "this will never work", another for "try again later". The policy requires `restartPolicy: Never`.
(Giving the rules names, so that the message is easier to read, is alpha in v1.38.)

### One bad batch must not spoil the rest

With a single limit for the whole Job, one hopeless batch uses up all the retries, and good batches are stopped. An
Indexed Job can have a limit for each index instead (stable since v1.33):

```yaml
completionMode: Indexed
backoffLimitPerIndex: 1        # one retry for each batch
maxFailedIndexes: 2            # but give up if more than two batches fail
```

In [manifests/one-bad-batch.yaml](manifests/one-bad-batch.yaml), batch 1 always fails:

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/one-bad-batch.yaml
kubectl wait --for=condition=Failed job/one-bad-batch --timeout=60s
kubectl get job one-bad-batch -o jsonpath='completed={.status.completedIndexes}  failed={.status.failedIndexes}{"\n"}'
```

```text
completed=0,2,3  failed=1
```

The Job counts as failed, because the work is not complete. But three of four batches are done, and the status names
the one that needs you.

### Enough is enough

Sometimes you need only one answer. Three workers search for the same thing, and the first result will do. A
**success policy** (stable since v1.33) in [manifests/first-answer.yaml](manifests/first-answer.yaml) says
`succeededCount: 1`:

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/first-answer.yaml
kubectl wait --for=condition=Complete job/first-answer --timeout=60s
kubectl get job first-answer
```

```text
NAME           STATUS     COMPLETIONS   DURATION   AGE
first-answer   Complete   1/3           11s        11s
```

`Complete` with 1 of 3. The other two workers would have needed more than a minute, and were stopped.

### Limits in time, and cleaning up

| Field | What it does |
|---|---|
| `activeDeadlineSeconds` | Stops the whole Job after this time, whatever the retries say |
| `ttlSecondsAfterFinished` | Deletes the finished Job and its Pods after this time |
| `suspend: true` | Stops the Pods and keeps the Job, to be continued later |

Without the second, finished Jobs stay for ever. You can add it to a Job that has already finished:

```bash
kubectl patch job first-answer --type merge -p '{"spec":{"ttlSecondsAfterFinished":5}}'
sleep 10; kubectl get job first-answer
```

The Job is `NotFound`, and its Pods and logs are gone with it. Choose a time that lets somebody read them on Monday
morning.

A Job's template cannot be changed after it was created. To run a corrected version, delete the Job, or use a new
name.

## On a schedule: CronJobs

A **CronJob** creates a Job at given times. [manifests/report.yaml](manifests/report.yaml) is deliberately awkward: it
starts every minute, and each run takes 90 seconds.

```yaml
schedule: "* * * * *"             # minute, hour, day of month, month, day of week
timeZone: Europe/Oslo
concurrencyPolicy: Forbid         # never start a second one while the first is running
startingDeadlineSeconds: 30       # a run that is more than 30 seconds late is skipped
```

What happens at the second minute, when the first run is still busy? Run three versions side by side: `report` as in the
file, `patient` without the deadline, and `pileup` with the default policy. This takes five minutes.

```bash
file=lessons/10-jobs-daemonsets/manifests/report.yaml
kubectl apply -f $file
sed 's/name: report/name: patient/; /startingDeadlineSeconds/d' $file | kubectl apply -f -
sed 's/name: report/name: pileup/; /startingDeadlineSeconds/d; s/Forbid/Allow/' $file | kubectl apply -f -
sleep 300; kubectl get jobs --sort-by=.metadata.name -o custom-columns=\
'JOB:.metadata.name,PLANNED:.metadata.annotations.batch\.kubernetes\.io/cronjob-scheduled-timestamp,CREATED:.metadata.creationTimestamp' \
  | grep -E 'JOB|report|patient|pileup'
```

Finished Jobs beyond the last three are cleaned up, so your list may be shorter than ours. As a table (times in UTC):

| Planned for | `Allow` (the default) | `Forbid`, no deadline | `Forbid`, 30 second deadline |
|---|---|---|---|
| 14:48:00 | 14:48:00 | 14:48:00 | 14:48:00 |
| 14:49:00 | 14:49:00, two at once | **14:49:33**, late | skipped |
| 14:50:00 | 14:50:00, two at once | skipped | 14:50:00 |
| 14:51:00 | 14:51:00, two at once | **14:51:13**, late | skipped |
| 14:52:00 | 14:52:00, two at once | still busy with the previous run | 14:52:00 |

`Allow` stacks them up. If a slow database makes every run slower, the runs overlap more, and the database becomes
slower still.

The middle column is the surprise. `Forbid` does not simply skip the run: Kubernetes remembers that one was missed,
and starts it the moment the previous run ends. The Job never rests, and its start times drift away from the
schedule. Only with `startingDeadlineSeconds` is a late run dropped. (Do not set it below 10. The controller looks
only every ten seconds.)

The third policy, `Replace`, stops the old run and starts the new one. That fits work where only the newest result
counts.

### Pausing is not forgetting

To stop a schedule for a while, set `suspend: true`. Pause `patient`, wait until its last run has ended and at least one
more was due, and resume it in the middle of a minute. This takes about three minutes:

```bash
kubectl delete cronjob pileup
kubectl patch cronjob patient -p '{"spec":{"suspend":true}}'
sleep 160; while [ "$(date +%S)" -lt 20 ] || [ "$(date +%S)" -gt 40 ]; do sleep 1; done
date -u +%T; kubectl patch cronjob patient -p '{"spec":{"suspend":false}}'
sleep 5; kubectl get jobs --sort-by=.metadata.creationTimestamp -o custom-columns=\
'JOB:.metadata.name,PLANNED:.metadata.annotations.batch\.kubernetes\.io/cronjob-scheduled-timestamp,CREATED:.metadata.creationTimestamp' | tail -1
```

```text
14:55:20
cronjob.batch/patient patched
patient-29975935   2026-12-29T15:55:00+01:00   2026-12-29T14:55:20Z
```

The run planned for 14:55 (15:55 in Oslo) had been missed. It ran **at once** when we resumed at 14:55:20, not at the
next full minute. A run that was due during a pause counts as missed, and the latest missed run is started when you
resume. Imagine an invoice run due on the 1st of each month, paused on the 31st and resumed on the 3rd at noon, in the
middle of the working day. With `startingDeadlineSeconds: 3600` it would have waited for the next month.

### Times and time zones

Without `timeZone` (stable since v1.27), a schedule follows the clock of the control plane, which is often UTC. The
report for "six in the morning" then arrives at seven or eight in Oslo, depending on the season. Kubernetes checks the
name, and it refuses the old trick of writing the zone into the schedule:

```bash
sed 's#Europe/Oslo#Mars/Olympus#' $file | kubectl apply -f -
sed 's#"\* \* \* \* \*"#"TZ=Europe/Oslo * * * * *"#' $file | kubectl apply -f -
```

```text
spec.timeZone: Invalid value: "Mars/Olympus": unknown time zone Mars/Olympus
spec.schedule: Invalid value: "TZ=Europe/Oslo * * * * *": cannot use TZ or CRON_TZ in schedule,
               use timeZone field instead
```

Avoid the hour in which the clocks change, usually between two and three at night. Once a year that hour does not
exist, and once a year it happens twice.

To test a CronJob without waiting for its time, start one run by hand:

```bash
kubectl create job manual --from=cronjob/report
kubectl delete cronjob report patient          # we are done with the schedules
```

A CronJob starts each run *about* once. In rare cases it can start two or none, which is one more reason to make the
work idempotent.

## On every machine: DaemonSets

Some programs serve the machine, not the customer: one that collects the logs of all Pods on it, or one that measures
its load. You want exactly one on each. [manifests/node-watch.yaml](manifests/node-watch.yaml) prints the load of its
machine:

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/node-watch.yaml
kubectl rollout status daemonset/node-watch
kubectl get daemonset
```

```text
NAME         DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR
node-watch   2         2         2       2            2           <none>
```

There is no `replicas` in the file. The number follows from the machines. But the cluster has three, and only two
have a Pod:

```bash
kubectl get nodes -o custom-columns='NODE:.metadata.name,TAINTS:.spec.taints[*].key'
```

```text
NODE                  TAINTS
ferry-control-plane   node-role.kubernetes.io/control-plane
ferry-worker          <none>
ferry-worker2         <none>
```

The control plane carries a **taint**, a mark that keeps Pods away. That is right for the booking app, and wrong for
something that must watch every machine. A Pod can declare that it tolerates the mark:

```yaml
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
```

```bash
kubectl patch daemonset node-watch -p '{"spec":{"template":{"spec":{"tolerations":[
  {"key":"node-role.kubernetes.io/control-plane","operator":"Exists","effect":"NoSchedule"}]}}}}'
kubectl rollout status daemonset/node-watch
kubectl get daemonset
```

`DESIRED` is now 3. A toleration is a permission, not a wish: it lets the Pod go
there but does not send it there (lesson 12).

### They stay when others must leave

Close one machine for new Pods with `kubectl cordon`, delete its `node-watch` Pod, and create a Deployment with four
copies:

```bash
kubectl cordon ferry-worker2
kubectl delete pod -l app=node-watch --field-selector spec.nodeName=ferry-worker2
kubectl create deployment plain --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --replicas=4 -- sleep 3600
kubectl rollout status deployment/plain
kubectl get pods -l 'app in (node-watch,plain)' \
  -o custom-columns='POD:.metadata.name,NODE:.spec.nodeName,STATUS:.status.phase'
kubectl uncordon ferry-worker2
```

```text
POD                      NODE                  STATUS
node-watch-7rjdt         ferry-control-plane   Running
node-watch-m2jmm         ferry-worker2         Running
node-watch-th5z6         ferry-worker          Running
plain-6d984d8c7f-5bm77   ferry-worker          Running
plain-6d984d8c7f-5s9lw   ferry-worker          Running
plain-6d984d8c7f-gfgxl   ferry-worker          Running
plain-6d984d8c7f-jknlk   ferry-worker          Running
```

All four ordinary Pods went to the open machine. The DaemonSet put its Pod back on the closed one. Kubernetes adds
several tolerations to DaemonSet Pods by itself, among them `node.kubernetes.io/unschedulable`, the taint that a
cordon sets. The reason is good: a machine that is being emptied still needs its network and its log collector. It is
also why `kubectl drain`, which empties a machine, refuses to continue until you add `--ignore-daemonsets` (lesson 21).

An update replaces one Pod at a time by default (`maxUnavailable: 1`). On two hundred machines that takes a while, so
raise it for large clusters.

## Design guidance

- **Ask what "finished" means.** Never: Deployment. At some point: Job. One per machine: DaemonSet.
- **Make the work safe to repeat.** Every tool in this lesson may run something twice.
- **Use `restartPolicy: Never`** in Jobs, so that failed Pods and their logs remain.
- **Give every Job an end:** `activeDeadlineSeconds` for one that hangs, `ttlSecondsAfterFinished` for one that is done.
- **Give every CronJob a policy, a deadline and a time zone.** The defaults allow overlap, no limit on lateness, and a
  clock you did not choose.
- **Watch for the run that did not happen.** Kubernetes reports a failed Job. A schedule that silently stopped
  reports nothing. `status.lastSuccessfulTime` of the CronJob tells you when it last worked;
  let your monitoring raise an alarm when that is too long ago.
- **Keep DaemonSets small.** Every megabyte you request is multiplied by the number of machines.

### When to use something else

If work arrives all day, a queue with a Deployment of workers is better than a CronJob that looks every minute. If
steps depend on each other, use a workflow tool that builds on Jobs. And if all Pods of a Job must start together or
not at all, as in distributed training, v1.38 can express that in the Job itself, but the feature is beta and off by
default (lesson 23).

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| The Job failed, and no Pod or log is left | `restartPolicy: OnFailure`, or a very short time to live | Use `Never`; keep finished Jobs longer |
| The Job never completes, but the work is done | A second container in the Pod keeps running | Declare the helper as a sidecar, see the exercise |
| `field is immutable` when applying a Job again | A Job's template cannot change | Delete it first, or use a new name |
| Runs of a CronJob overlap | `concurrencyPolicy` defaults to `Allow` | `Forbid` or `Replace` |
| A Job starts the moment you resume the schedule | The missed run is made up for | Set `startingDeadlineSeconds` |
| The report comes an hour or two early or late | No `timeZone`, so the control plane's clock applies | Set `timeZone` |
| A DaemonSet has fewer Pods than there are machines | A taint, or not enough free CPU or memory | Compare `kubectl get nodes` with the taints; add a toleration |

## Break it, then fix it

```bash
kubectl apply -f lessons/10-jobs-daemonsets/manifests/broken.yaml
sleep 20; kubectl get job never-done
kubectl logs job/never-done -c worker
```

```text
NAME         STATUS    COMPLETIONS   DURATION   AGE
never-done   Running   0/1           20s        20s

{"msg":"batch started","batch":"7"}
{"msg":"batch finished","batch":"7"}
```

The batch is finished after five seconds. The Job would still be `Running` tomorrow. Why, and how do you fix it without
removing the helper?

<details>
<summary>Hint</summary>

Look at the `READY` column of the Pod: `1/2`. When is a *Pod* finished? You need a kind of container that is allowed to
be left over.

</details>

<details>
<summary>Solution</summary>

A Pod succeeds when **all** its ordinary containers have ended, and `log-helper` never does. Turn it into a sidecar:
move it from `containers` to a list called `initContainers`, next to `containers`, and give it `restartPolicy: Always`:

```yaml
initContainers:
  - name: log-helper
    image: registry.k8s.io/e2e-test-images/busybox:1.37.0-1
    command: ["sh", "-c", "while true; do sleep 5; done"]
    restartPolicy: Always
```

A sidecar starts before the main container, runs beside it, and does not count when Kubernetes decides whether the Pod
is finished. It is stopped when the main container ends. Delete the old Job and apply the corrected file. Ours completed
after 14 seconds.

</details>

## The story so far

The booking service answers customers, keeps its data, prints its tickets at night, writes a report on schedule, and every
machine has a watcher. All of it still lives inside the cluster. Lesson 11 opens the door to the outside.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| High `parallelism` | Finished sooner | More load on whatever the Pods share |
| Many small batches | Little is lost when one fails | Starting Pods takes a larger share of the time |
| `restartPolicy: Never` | Every failure leaves a Pod and a log | More Pods to clean up |
| High `backoffLimit` | Survives long disturbances | Hopeless work is noticed late |
| `Forbid` with a deadline | No overlap, no drift | Some runs are skipped |
| DaemonSet | Every machine is covered, new ones too | A fixed cost per machine |

## Check yourself

**1. `backoffLimit` is 3. How many Pods can a failing Job with one completion create?**

<details>
<summary>Answer</summary>

Four with `restartPolicy: Never`: the first attempt and three retries. With `OnFailure` there is one Pod, which is
restarted in place and deleted at the end.

</details>

**2. Your payment Job finished half its work when the machine failed. What does Kubernetes do, and what must you have done?**

<details>
<summary>Answer</summary>

It starts a new Pod for that piece of work, which begins again from the start. You must have made the work safe to
repeat, for example by recording each payment under a unique number and skipping those that exist.

</details>

**3. A nightly CronJob with `Forbid` and no deadline takes 25 hours. What do you see?**

<details>
<summary>Answer</summary>

Each run starts as soon as the previous one ends, because the missed start is made up for. The Job runs without a
break, and the start time moves later every day.

</details>

**4. You resume a CronJob that was paused for a week. How many Jobs start immediately?**

<details>
<summary>Answer</summary>

One, for the most recent missed time, unless `startingDeadlineSeconds` is set and that time has passed. The earlier
ones are not made up for.

</details>

**5. Why does a DaemonSet Pod appear on a machine you have just cordoned?**

<details>
<summary>Answer</summary>

DaemonSet Pods automatically tolerate the taint that a cordon sets, so that a closed machine keeps its basic services.

</details>

## Key points

- A Job counts successes. A Deployment counts running copies.
- An index lets Pods share work without talking to each other.
- Decide which failures deserve another try, and say so with exit codes.
- `OnFailure` can delete the evidence. Prefer `Never`.
- `Forbid` postpones a run; a deadline skips it. Resuming a schedule may start a run at once.
- A DaemonSet follows the machines, and taints decide which ones count.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-10
kubectl get nodes          # none should say SchedulingDisabled; otherwise: kubectl uncordon <name>
```

To check everything in this lesson automatically: `bash lessons/10-jobs-daemonsets/verify.sh`

## Read more

- [Jobs](https://kubernetes.io/docs/concepts/workloads/controllers/job/)
- [CronJob](https://kubernetes.io/docs/concepts/workloads/controllers/cron-jobs/)
- [DaemonSet](https://kubernetes.io/docs/concepts/workloads/controllers/daemonset/)
- [Sidecar containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/)
