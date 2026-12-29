# 08. Resources: how much an app asks for, and how much it may take

[Previous: Health and lifecycle](../07-health-lifecycle/README.md) | [Course home](../../README.md) | [Next: Storage and StatefulSets](../09-storage-stateful/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 and 07

**After this lesson you can** explain why a Pod does not fit on an idle machine, tell a throttled app from a
killed one, choose sensible numbers for CPU and memory, protect a namespace with defaults and a budget, and
change a running Pod's resources without restarting it.

## In plain words

A tour company reserves eighty of a hotel's hundred rooms. Only five guests turn up. You arrive in the evening
and ask for thirty rooms for your own group. The corridors are dark and silent, but the receptionist shakes her
head: the hotel is full. She does not walk around and count sleeping guests. She looks in the reservation book,
and the book says that twenty rooms are free.

That is the first of two numbers in this lesson: what you **reserve**. It decides where you can stay, whether or
not you use it.

The second number is what you **may use**. The hotel handles this in two very different ways. If your group uses
too much hot water, the water simply runs slower. Everyone still gets a shower, eventually. But if you bring
twenty people into a room meant for four, the fire officer does not slow you down. He ends the party.

In Kubernetes, processor time behaves like the hot water, and memory like the room. Remember which is which, and
most of this lesson follows.

## Words you will meet

| Word | Meaning |
|---|---|
| Request | How much CPU or memory is reserved for a container |
| Limit | The most a container may use |
| `100m` | One hundred thousandths of a CPU core: a tenth of a core |
| `64Mi` | 64 mebibytes of memory, a little over 67 million bytes |
| Scheduler | The part of the cluster that chooses a machine for each new Pod |
| Throttling | Making a container wait because its CPU time is used up |
| OOMKilled | Killed for using too much memory. OOM is short for "out of memory" |
| QoS class | Quality of service: a label Kubernetes derives from your numbers |
| Eviction | Removing a Pod from a machine that runs short of something |

## The problem

In lesson 07 the app got a tenth of a core and fell apart under load. Leaving the numbers out is no better. A Pod
without numbers can be placed on a machine that is already busy, can use all its memory, and is among the first
to go when space runs out. The reports and the booking page then compete, and the winner is a matter of chance.

You need a way to tell the cluster what an app needs, what it may take, and who matters most.

## How it works

```yaml
resources:
  requests:
    cpu: 100m
    memory: 32Mi
  limits:
    cpu: 100m
    memory: 64Mi
```

![A Pod's requests go to the scheduler, which compares them with the free reservations on each machine: it fits, or the Pod stays Pending. On the machine, the limits apply: above the CPU limit the container is slowed down, above the memory limit it is killed.](images/requests-limits.png)

The two halves are used by different parts of the cluster at different times. **Requests** are used before the
Pod starts, by the scheduler. **Limits** are used while it runs, and the Linux kernel enforces them.

Units matter. CPU is counted in cores, and `1000m` is one core. For memory use `Mi` and `Gi`. A lower-case `m`
is legal for memory too, and means a thousandth of a byte. The exercise shows where that leads.

If you set only a limit, the request becomes the same number. We gave a container nothing but
`limits: {memory: 64Mi}`, and Kubernetes stored `requests: {memory: 64Mi}` next to it.

## Requests: the reservation book

```bash
kubectl create namespace lesson-08
kubectl config set-context --current --namespace lesson-08
kubectl get nodes -o custom-columns='NODE:.metadata.name,CPU:.status.allocatable.cpu'
```

On our machine, each of the two workers offers 12 CPUs. In a four-core codespace you will see 4.
[manifests/greedy.yaml](manifests/greedy.yaml) reserves CPU and then does nothing but sleep. The first two lines
below make each copy ask for 60% of a node, whatever its size:

```bash
cpus=$(kubectl get node ferry-worker -o jsonpath='{.status.allocatable.cpu}')
sed "s/cpu: \"7\"/cpu: $((cpus * 600))m/" lessons/08-resources/manifests/greedy.yaml | kubectl apply -f -
kubectl rollout status deployment/greedy
kubectl scale deployment greedy --replicas=3
sleep 10; kubectl get pods -o wide
kubectl get events --field-selector reason=FailedScheduling
```

```text
NAME                      READY   STATUS    AGE   NODE
greedy-5778d44dbb-gj47x   0/1     Pending   10s   <none>
greedy-5778d44dbb-gqtpj   1/1     Running   10s   ferry-worker2
greedy-5778d44dbb-mtxqz   1/1     Running   11s   ferry-worker
```

The event of the waiting Pod, shortened:

```text
Warning  FailedScheduling  0/3 nodes are available: 1 node(s) had untolerated taint(s),
                           2 Insufficient cpu.
```

There is not enough CPU, says the scheduler, and the machine's own description agrees:

```bash
kubectl describe node ferry-worker | grep -A6 '^Allocated resources'
```

```text
Allocated resources:
  Resource           Requests     Limits
  cpu                7300m (60%)  0 (0%)
  memory             66Mi (0%)    0 (0%)
```

What was the machine doing at that moment? It was using **0.19 of its 12 cores**. The scheduler never looks at
use, only at the sum of the requests. That is a sensible rule: the quiet app may become busy in an hour, and then
its reservation must hold. But it means that a request that is too large costs real money, even though nobody
uses the CPU. A cluster can be full and idle at the same time.

(The third machine is the control plane. Ordinary Pods stay away from it because of a *taint*, which lesson 12
explains.)

```bash
kubectl delete deployment greedy
```

## The CPU limit: slower, never dead

[manifests/count.yaml](manifests/count.yaml) counts to one million in three Pods. The work is identical. Only the
CPU limit differs.

```bash
kubectl apply -f lessons/08-resources/manifests/count.yaml
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/no-limit pod/half-core pod/tenth-core --timeout=120s
for pod in no-limit half-core tenth-core; do echo "== $pod"; kubectl logs $pod; done
```

In each log, `real` is the time on the clock, and `user` plus `sys` is the processor time. One of our runs gave:

| Pod | CPU limit | Processor time used | Time on the clock |
|---|---|---|---|
| `no-limit` | none | 1.4 s | 1.6 s |
| `half-core` | 500m | 1.4 s | 2.8 s |
| `tenth-core` | 100m | 1.4 s | **14.1 s** |

All three needed the same processor time, but `tenth-core` took nine times as long as `no-limit`. The kernel shares
out time in slices of a tenth of a second. A limit of `100m` means ten milliseconds in each slice. When those are
used, the container stands still until the next slice begins. That is **throttling**.

For a web service this shows up as mysterious slowness. [manifests/cpu.yaml](manifests/cpu.yaml) runs the booking
app twice, `capped` with a CPU limit of `100m` and `free` without one. Eight clients ask each for a piece of work
of 100 ms, again and again, for ten seconds:

```bash
kubectl apply -f lessons/08-resources/manifests/cpu.yaml
kubectl wait --for=condition=Ready pod/capped pod/free
bash lessons/08-resources/work-test.sh lesson-08
```

```text
capped   265 answered   median  290 ms   slowest  630 ms
free     567 answered   median  100 ms   slowest  230 ms
```

(`/work?ms=100` stops when the clock says 100 ms have passed, however little it got done. A real calculation, like
the counting above, would suffer much more.)

Nothing in `kubectl get pods` hints at this. No restart, no event, no warning. You find it in the numbers that
each kubelet publishes. They are refreshed every few seconds:

```bash
sleep 20
NODE=$(kubectl get pod capped -o jsonpath='{.spec.nodeName}')
kubectl get --raw /api/v1/nodes/$NODE/proxy/metrics/cadvisor \
  | grep 'container="booking".*pod="capped"' | grep -E 'cfs_periods_total|cfs_throttled_periods_total'
```

The lines are long. Trimmed to the name and the first number, ours said:

```text
container_cpu_cfs_periods_total            109
container_cpu_cfs_throttled_periods_total  105
```

In 105 of 109 slices the container was made to wait. A monitoring system can collect these
counters and warn you when the share rises.

This also completes the story of lesson 07: the app was throttled, the liveness probe timed out, and a healthy
container was restarted. The CPU limit caused it, and the probe made it worse.

## The memory limit: no second chance

Memory cannot be handed out in slices. A program that has a piece of memory keeps it.
[manifests/hungry.yaml](manifests/hungry.yaml) reads an endless file and stores everything, with a limit of 64 Mi:

```bash
kubectl apply -f lessons/08-resources/manifests/hungry.yaml
kubectl wait --for=jsonpath='{.status.phase}'=Failed pod/hungry --timeout=60s
kubectl get pod hungry
kubectl describe pod hungry | grep -A3 'State:'
```

```text
NAME     READY   STATUS      RESTARTS   AGE
hungry   0/1     OOMKilled   0          3s

State:          Terminated
  Reason:       OOMKilled
  Exit Code:    137
```

It started and ended within the same second. No request to stop, no grace period, no `preStop`: the kernel ends the
process on the spot. The app has no chance to write a last log line, which is why the log of such a container often
ends without a clue.

You met exit code 137 in lesson 07, for an app that ran out of grace period. The **reason** tells them apart:
`OOMKilled` is memory, `Error` with 137 is a kill for another cause.

In a Deployment, the container is started again, grows again, and is killed again, with a longer wait each time. If
an app is killed for memory every few hours, it probably leaks, and a higher limit only makes the hours longer.

### Compare them once more

| | CPU | Memory |
|---|---|---|
| Can be taken back | Yes, instantly | No |
| Above the limit | The app waits | The app is killed |
| You notice | Slow answers, failed probes | Restarts, `OOMKilled` |
| Without a limit | Uses idle CPU, which harms nobody as long as requests are honest | Can use up the whole machine and hurt its neighbours |

## Who goes first when space runs out

Kubernetes derives a **QoS class** from your numbers. [manifests/qos.yaml](manifests/qos.yaml) has one Pod of each:

```bash
kubectl apply -f lessons/08-resources/manifests/qos.yaml
kubectl wait --for=condition=Ready pod/guaranteed pod/burstable pod/besteffort
for pod in guaranteed burstable besteffort; do
  kubectl get pod $pod -o jsonpath='{.status.qosClass}{" "}'; kubectl exec $pod -- cat /proc/1/oom_score_adj
done
```

| Class | Your numbers | `oom_score_adj` in our Pods |
|---|---|---|
| Guaranteed | Requests equal limits, for CPU and memory, in every container | -997 |
| Burstable | Some numbers, but not that | 999 |
| BestEffort | None at all | 1000 |

The last column is a value the kubelet gives to the Linux kernel. When a machine runs completely out of memory, the
kernel ends processes with a high score first. Our Burstable Pod scores almost as badly as the one without
numbers, because it reserves only 32 Mi on a machine with 31 Gi. A larger memory request gives a lower score.

Usually the kubelet acts earlier. When free memory falls below a threshold (100 Mi by default on Linux), it
**evicts** Pods. It does not choose by class. It first takes Pods that use **more than they requested**, in order of
priority and then of how far they are above their request. Pods that stay within their request are last. A Pod
without a request is always above it, which is why BestEffort Pods usually go first.

The lesson is simple: **an honest memory request is your best protection.** We did not fill up a machine to
demonstrate eviction, because other work shares ours. The order above is from the Kubernetes documentation.

## One budget for the whole Pod

Many Pods have a main container and helpers. With a limit on each, one container can starve while its neighbour has
plenty to spare. Since v1.38, **Pod-level resources** are stable: you give one budget to the Pod, and its containers
share it. From [manifests/shared.yaml](manifests/shared.yaml):

```yaml
spec:
  resources:
    requests:
      cpu: 200m
      memory: 64Mi
    limits:
      cpu: 200m
      memory: 128Mi
  containers:
    - name: booking
      image: ferry/booking:v1
    - name: helper
      image: registry.k8s.io/e2e-test-images/busybox:1.37.0-1
      command: ["sleep", "86400"]
```

You can still give a container its own numbers inside the budget. For scheduling and for the QoS class, the Pod's
numbers win.

### Changing a running Pod

For years, new numbers meant a new Pod. Now you can **resize in place**: stable since v1.35 for containers, and since
v1.38 for Pod-level resources. The change goes through a separate door called `resize`:

```bash
kubectl apply -f lessons/08-resources/manifests/shared.yaml
kubectl wait --for=condition=Ready pod/shared
kubectl exec shared -c helper -- cat /sys/fs/cgroup/cpu.max
kubectl patch pod shared --subresource resize --patch \
  '{"spec":{"resources":{"requests":{"cpu":"1"},"limits":{"cpu":"1","memory":"256Mi"}}}}'
kubectl wait --for=jsonpath='{.status.resources.limits.cpu}'=1 pod/shared --timeout=60s
kubectl exec shared -c helper -- cat /sys/fs/cgroup/cpu.max
kubectl get pod shared -o jsonpath='restarts: {.status.containerStatuses[*].restartCount}{"\n"}'
```

`cpu.max` is the limit that the kernel applies: microseconds per slice of 100,000. We also counted to one million in
the `helper` container before and after:

| | Before | After |
|---|---|---|
| `cpu.max` | 20000 of 100000 | 100000 of 100000 |
| Counting to one million | 6.9 s | 2.7 s |
| Restarts of both containers | 0 and 0 | 0 and 0 |

The processes never noticed, apart from being faster. The kubelet confirmed it with an event, `Pod resize
completed`, and `status.resources` shows the numbers in force. That field followed a few seconds after the kernel, so
check it, not the command's `patched`.

Not every wish is granted. Ask for 500 CPUs, and then for nearly all of the machine:

```bash
resize() {
  kubectl patch pod capped --subresource resize --patch "{\"spec\":{\"containers\":[{\"name\":\"booking\",
    \"resources\":{\"requests\":{\"cpu\":\"$1\"},\"limits\":{\"cpu\":\"$1\"}}}]}}"
}
cpus=$(kubectl get node ferry-worker -o jsonpath='{.status.allocatable.cpu}')
resize 500
resize "$((cpus * 1000 - 50))m"
sleep 5; kubectl get pod capped -o jsonpath='{.status.conditions[?(@.type=="PodResizePending")]}'; echo
```

```text
Error from server (Forbidden): pods "capped" is forbidden: node didn't have enough allocatable
resources: cpu, requested: 500000, allocatable: 12000
```

```text
PodResizePending  Deferred: Node didn't have enough resource: cpu, requested: 11950, used: 1150,
                  capacity: 12000
```

The first can never work and is refused. The second might work later, so the Pod keeps its old size and Kubernetes
tries again.

Since v1.38 it may also **make** room. If the waiting Pod has a higher priority than others on its machine, the
scheduler can remove those to let it grow (`InPlacePodVerticalScalingSchedulerPreemption`, beta and on by default).
Our Pods all have the same priority, so nobody had to leave. Lesson 12 explains priorities. Until then, know that a
resize of an important Pod can end a less important one.

Some more limits of the feature: the QoS class cannot change, and lowering memory below what is in use is not
applied until use falls. Many programs also read their memory limit once, at the start. For those, set
`resizePolicy` with `restartPolicy: RestartContainer` for memory. And remember that you changed one **Pod**. The
Deployment still has the old numbers, and the next Pod it creates will use them. Change the template too.

## Rules for a whole namespace

You cannot check every manifest yourself. Two objects help.

A **ResourceQuota** is a budget for a namespace. [manifests/quota.yaml](manifests/quota.yaml) allows requests of two
cores and 2 Gi, memory limits of 4 Gi in total, and twenty Pods. We applied it and created a Deployment without any
numbers:

```bash
kubectl create namespace lesson-08-team
kubectl -n lesson-08-team apply -f lessons/08-resources/manifests/quota.yaml
kubectl -n lesson-08-team create deployment booking --image=ferry/booking:v1 --replicas=2
sleep 4; kubectl -n lesson-08-team get deployment,pod
```

```text
deployment.apps/booking created
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/booking   0/2     0            0           5s
```

The command succeeded, and there are no Pods. No error either, unless you look one level down, at the ReplicaSet's
events:

```bash
kubectl -n lesson-08-team get events --field-selector reason=FailedCreate | head -2
```

```text
Warning  FailedCreate  replicaset/booking-cf4467bc5  Error creating: pods "booking-cf4467bc5-x69sh" is
forbidden: failed quota: team-budget: must specify limits.memory for: booking; requests.cpu for: booking;
requests.memory for: booking
```

A quota on a resource makes that number compulsory for every Pod. **A Deployment with no Pods at all is a reason to
read the events of its ReplicaSet.**

A **LimitRange** supplies the missing numbers. [manifests/limitrange.yaml](manifests/limitrange.yaml) gives each
container without numbers a request of 50m and 64 Mi and a memory limit of 128 Mi, and refuses anything above 1 Gi:

```bash
kubectl -n lesson-08-team apply -f lessons/08-resources/manifests/limitrange.yaml
kubectl -n lesson-08-team rollout restart deployment booking
kubectl -n lesson-08-team rollout status deployment booking
kubectl -n lesson-08-team get pod -l app=booking \
  -o jsonpath='{.items[0].spec.containers[0].resources}'
```

```text
{"limits":{"memory":"128Mi"},"requests":{"cpu":"50m","memory":"64Mi"}}
```

Nobody edited the Deployment. The numbers are added when a Pod is created, so existing Pods keep what they had. Use
the two together: the quota limits the team, and the LimitRange keeps the quota from being a trap.

## How to choose the numbers

Guess, measure, correct. A first guess that is wrong by half is better than none.

1. **Memory request:** what the app uses on a busy day, plus some margin. **Memory limit:** the same, or a little
   above. If the limit is far above the request, the machine may promise more than it has.
2. **CPU request:** what the app uses in normal busy hours. When a machine is full, CPU time is shared in proportion
   to the requests, so this number is also your place in the queue.
3. **CPU limit:** often best left out for services that answer people. Idle CPU cannot be saved for later, and
   throttling made our app answer fewer than half as many requests. Set one when you need the same speed every time, when
   you sell fixed sizes, or when you cannot trust the neighbours.
4. **Run it under real load for a week,** compare use with requests, and correct. Lesson 13 installs
   `kubectl top`, which shows the use.

A CPU request without a limit and equal memory numbers is a good start for a web service. It makes the Pod Burstable,
and that is fine: with memory use inside its request, it is among the last to be evicted.

### When you should not choose them yourself

If the right number changes all the time, let the cluster adjust: more copies, or larger ones (lesson 13). For an app
with steady, very sensitive timing, Guaranteed with whole cores allows the machine's administrator to give it cores of
its own.

## Something that surprises: a full disk that was not

While we prepared the exercise below, a Pod with a one-letter mistake in its memory limit refused to start, and gave
this reason:

```text
MountVolume.SetUp failed for volume "kube-api-access-28lqg" : write
/var/lib/kubelet/pods/.../token: no space left on device
```

The disk had hundreds of gigabytes free. The message is true all the same, and the exercise lets you find out why.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `Pending`, `Insufficient cpu`, machines idle | Requests are far above real use | Lower the requests; compare with measurements |
| Slow answers, no errors, low average CPU | Throttling | Check `cfs_throttled_periods_total`; raise or remove the CPU limit |
| Restarts with `OOMKilled` | Memory limit too low, or a leak | Watch use over time: a plateau needs a higher limit, a steady climb needs a fix |
| A Deployment with zero Pods and no error | A quota refused them | Events of the ReplicaSet; add numbers or a LimitRange |
| Numbers return to old values after a release | Only the Pod was resized | Change the Deployment as well |
| `pod updates may not change fields other than...` | A normal edit instead of a resize | Add `--subresource resize` |

## Break it, then fix it

```bash
kubectl apply -f lessons/08-resources/manifests/broken.yaml
sleep 5; kubectl get pod tiny
kubectl describe pod tiny | tail -2
```

The Pod stays in `ContainerCreating` and reports that there is no space left. Which space?

<details>
<summary>Hint</summary>

`kubectl apply` printed two warnings. Read them again. Then remember from lesson 06 where a token that is
mounted into a Pod is stored: on the disk, or somewhere else?

</details>

<details>
<summary>Solution</summary>

The file says `memory: 128m`, and `m` means a thousandth. The limit is 0.128 bytes. The warning said so:
`fractional byte value "128m" is invalid, must be an integer`. Kubernetes places the Pod's identity token in a file
system held in memory, and the size of that file system is capped by the Pod's memory limit. You can see it in a
healthy Pod: with a limit of 32 Mi, `mount` shows `size=32768k`. With almost no memory allowed, there is no space for
the token, and the kernel reports a full device.

Write `128Mi` for the limit and `64Mi` for the request, delete the Pod, and create it again.

</details>

## The story so far

The booking service reserves what it needs, cannot harm its neighbours, and tells the cluster how to treat it. So far
every booking lives in a Pod's memory, though, and lesson 07 showed that one restart wipes it out. Lesson 09 gives the
data a home that outlives the Pod.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| High requests | A safe place under pressure | Idle capacity that you pay for |
| Low requests | More Pods per machine | Slowness and eviction when all are busy |
| A CPU limit | Predictable speed, protected neighbours | Throttling while cores stand idle |
| Memory limit equal to request | No surprises from overcommitment | No room for a rare peak |
| Pod-level budget | Containers share what is free | Less protection between them |
| Resize in place | No restart | A Pod that no longer matches its Deployment |

## Check yourself

**1. A machine uses 5% of its CPU, yet a new Pod does not fit. Why?**

<details>
<summary>Answer</summary>

The scheduler adds up requests, not use. The Pods on that machine have reserved nearly everything. Lower the requests
that are far above real use.

</details>

**2. An app is slow at busy times, has no restarts and no errors. What do you check first?**

<details>
<summary>Answer</summary>

Whether it has a CPU limit and is throttled. Compare `container_cpu_cfs_throttled_periods_total` with
`container_cpu_cfs_periods_total`.

</details>

**3. Two containers show exit code 137. How do you know which ran out of memory?**

<details>
<summary>Answer</summary>

By the reason. `OOMKilled` means the memory limit. `Error` with 137 means a kill for another cause, often a grace
period that ended.

</details>

**4. Which Pod is evicted first: a Burstable one that uses twice its memory request, or a Burstable one that stays below its request?**

<details>
<summary>Answer</summary>

The first. The kubelet begins with Pods that use more than they requested. The class name is the same for both, and
the honest request makes the difference.

</details>

**5. You resize a Pod of a Deployment, and it works. A week later the old numbers are back. What happened?**

<details>
<summary>Answer</summary>

The Pod was replaced, by a release or by a lost machine, and the new one was created from the Deployment's template,
which still had the old numbers.

</details>

## Key points

- Requests decide where a Pod fits, whether or not it uses them.
- Too much CPU makes you wait. Too much memory ends you.
- Throttling is silent. Look for it when an app is slow and nothing is red.
- An honest memory request is the best protection against eviction.
- A quota without defaults produces Deployments without Pods.
- Resize changes the Pod. Change the template too.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-08 lesson-08-team
```

To check everything in this lesson automatically: `bash lessons/08-resources/verify.sh`

## Read more

- [Resource management for Pods and containers](https://kubernetes.io/docs/concepts/configuration/manage-resources-containers/)
- [Node-pressure eviction](https://kubernetes.io/docs/concepts/scheduling-eviction/node-pressure-eviction/)
- [Resize the resources assigned to Pods](https://kubernetes.io/docs/tasks/configure-pod-container/resize-pod-resources/)
