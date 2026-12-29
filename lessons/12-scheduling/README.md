# 12. Scheduling: which node, and why not

[Previous: Gateway API](../11-gateway-api/README.md) | [Course home](../../README.md) | [Next: Autoscaling](../13-autoscaling/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 and 08

**After this lesson you can** read a scheduler message and know what to change, keep copies of an app
apart, reserve nodes for special work, decide who gives way when the cluster is full, and explain why a
cluster stays lopsided after maintenance.

## In plain words

A warden runs a mountain hut with several sleeping rooms. When a walker arrives, the warden decides on a
room in two steps. First she crosses out the rooms that are impossible: that one is full, that one has no
lower bunk and this walker has a bad knee, that one is kept for the rescue team. Then she looks at the
rooms that are left and picks the most sensible one, perhaps the emptiest, or one away from the rest of
the same group so that a single snorer does not wake them all.

If every room is crossed out, the walker waits in the hall. The warden does not argue. She keeps a note of
what was wrong with each room, and as soon as somebody leaves, she looks again.

On a stormy night a rescue team arrives and every bunk is taken. Someone who only came for fun is asked
to get up.

And one more rule: once you are asleep, she does not move you. Not even when a better room becomes free.

## Words you will meet

| Word | Meaning |
|---|---|
| Scheduler | The part of Kubernetes that chooses a node for each new Pod |
| Filter and score | Its two steps: remove the impossible nodes, then rank the rest |
| Node label | A tag on a node, for example `disk=ssd` |
| Affinity, anti-affinity | A Pod's wish to be near, or away from, certain nodes or Pods |
| Topology key | A node label that defines "the same place", such as the same node or the same zone |
| Taint | A mark on a node that keeps Pods away |
| Toleration | A Pod's permission to ignore a taint |
| Preemption | Removing less important Pods to make room for a more important one |
| PodDisruptionBudget | A limit on how many copies of an app may be taken down on purpose at the same time |

## The problem

You create a Pod and it stays `Pending`. No log, no crash, no restart, because nothing has started. The
only clue is one long sentence in the events:

```text
0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 Insufficient cpu. preemption: 0/3 nodes
are available: 3 Preemption is not helpful for scheduling.
```

Most people read the first four words and guess. The sentence is a complete answer, and by the end of this
lesson you will read it like one.

The opposite problem is quieter. Everything runs, but all copies of the booking service are on one node,
and when that node fails the service is gone. Nobody told the scheduler that this matters.

## How it works

A new Pod has an empty field, `spec.nodeName`. The scheduler watches for such Pods, chooses a node and
fills in the field. Then the kubelet on that node starts the containers. That is all the scheduler ever
does: it decides **once** per Pod, and never moves one that is running.

![How a node is chosen. 1: a new Pod waits in the queue, important ones first. 2: the filter removes nodes that cannot run it. 3: the score ranks the nodes that are left. 4: the Pod gets the best node. If the filter leaves no node, step 3 is instead: look for less important Pods to remove. If that does not help either, the Pod stays Pending until something in the cluster changes.](images/filter-and-score.png)

**Filter** asks yes or no questions about every node. Is there enough unreserved CPU and memory for the
Pod's requests? Does the node have the labels the Pod demands? Does the Pod tolerate the node's taints? Can
the node reach the Pod's volume? One "no" is enough to remove the node.

Note the word **unreserved**. The scheduler compares requests with requests (lesson 08). It does not look
at how busy a node really is. An idle node whose capacity is fully requested is full.

**Score** ranks the nodes that remain: a more balanced use of resources, a better spread of this app's
copies, the image already present, and the preferences you wrote down.

### Read the message from left to right

The message is the result of the filter, counted per reason:

| Part of the message | What it says | What you can change |
|---|---|---|
| `0/3 nodes are available` | Three nodes checked, none suitable | |
| `1 node(s) had untolerated taint(s)` | One node keeps this Pod away | Often the control plane, and correct |
| `2 Insufficient cpu` | The request does not fit in what is unreserved | Lower the request, free space, add a node |
| `didn't match Pod's node affinity/selector` | The label the Pod demands is not there | Fix the label or the Pod |
| `didn't match pod anti-affinity rules` | A Pod it must avoid is there | More nodes, or a softer rule |
| `didn't match pod topology spread constraints` | Placing it there would be too uneven | See below |
| `didn't match PersistentVolume's node affinity` | Its data is on another node | Lesson 09 |

The counts add up to the number of nodes, so subtract the ones that are meant to be excluded and look at
the rest. Our 1.38 cluster does not name the taint in the message. `kubectl describe node NAME` does,
under `Taints`.

The part after `preemption:` answers a second question: would removing less important Pods help?
`Preemption is not helpful` means that it would not, for example because the node simply is too small.
`No preemption victims found` means that it would, but there is nobody less important to remove.

## Telling the scheduler what you want

Prepare a namespace, and keep the names of your two workers in variables:

```bash
kubectl create namespace lesson-12
kubectl config set-context --current --namespace lesson-12
read -r FIRST SECOND <<<"$(kubectl get nodes -l '!node-role.kubernetes.io/control-plane' \
  -o jsonpath='{.items[0].metadata.name} {.items[1].metadata.name}')"
echo "$FIRST $SECOND"
```

In the outputs, node names are shortened to `worker` and `worker2`.

### "Only there" and "rather there"

[manifests/fast-disk.yaml](manifests/fast-disk.yaml) has two Pods. The first **demands** a node with a
label, the second **prefers** one:

```yaml
# Pod "must"
  nodeSelector:
    disk: ssd
```

```yaml
# Pod "rather"
  affinity:
    nodeAffinity:
      preferredDuringSchedulingIgnoredDuringExecution:
        - weight: 50
          preference:
            matchExpressions:
              - key: disk
                operator: In
                values:
                  - ssd
```

```bash
kubectl apply -f lessons/12-scheduling/manifests/fast-disk.yaml
kubectl describe pod must
```

No node has that label yet. `rather` runs at once, because a preference only changes the score. `must`
waits, because a demand is a filter:

```text
0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 node(s) didn't match Pod's node affinity/selector.
```

Add the label, and `must` gets its node, in our runs after 0.3 to 3 seconds. Nobody had to restart
anything:

```bash
kubectl label node "$SECOND" disk=ssd
kubectl wait --for=condition=Ready pod/must
kubectl label node "$SECOND" disk-          # and remove it again
kubectl get pod must
```

After the label is gone, the Pod is **still running**. That is the meaning of the clumsy name
`IgnoredDuringExecution`: rules count when a Pod is placed, and are ignored afterwards.

`nodeSelector` is the short form. Node affinity also has a `required...` form with richer rules: several
allowed values, `NotIn`, `Exists`. Use the short form until you need more.

### "Stay away": taints and tolerations

Labels attract Pods. They do not stop others from coming. To reserve a node, put a **taint** on it:

```bash
kubectl taint node "$SECOND" dedicated=reports:NoSchedule
```

New Pods now avoid the node, unless they carry a matching **toleration**:

```yaml
  tolerations:
    - key: dedicated
      operator: Equal
      value: reports
      effect: NoSchedule
```

A toleration is a pass, not a ticket. We started six Pods with this toleration while the taint was in
place:

```text
guest-1    Running   worker2
guest-2    Running   worker2
guest-3    Running   worker2
guest-4    Running   worker
guest-5    Running   worker
guest-6    Running   worker2
```

Two of them went to the ordinary node. If a workload must run **only** on its special nodes, it needs both:
the taint keeps others out, and a node selector or affinity brings the right Pods in.

The effect decides how strict the taint is:

| Effect | New Pods | Pods already there |
|---|---|---|
| `PreferNoSchedule` | Avoided if possible | Stay |
| `NoSchedule` | Refused | Stay |
| `NoExecute` | Refused | **Removed**, unless they tolerate it |

You have met taints before. The control plane node carries one, which is why your apps are not on it. And
when a node stops answering, Kubernetes taints it with `NoExecute`, which is how its Pods get removed.
Remove your taint with a minus sign at the end:

```bash
kubectl taint node "$SECOND" dedicated-
```

### "Not all in one place": topology spread

The scheduler has a mild built-in preference to spread the copies of an app. If you depend on it, say so.
A **topology spread constraint** limits how uneven the placement may be. Here is the version that most
people write first, [manifests/spread-naive.yaml](manifests/spread-naive.yaml):

```yaml
      topologySpreadConstraints:
        - maxSkew: 1                             # allowed difference between places
          topologyKey: kubernetes.io/hostname    # a place is a node
          whenUnsatisfiable: DoNotSchedule       # a rule, not a wish
          labelSelector:
            matchLabels:
              app: booking                       # which Pods to count
```

Three copies on two workers: two on one and one on the other, a difference of one. That should be allowed.

```bash
kubectl apply -f lessons/12-scheduling/manifests/spread-naive.yaml
sleep 5
kubectl get pods -l app=booking -o wide
kubectl get events --field-selector reason=FailedScheduling
```

```text
NAME                       STATUS    NODE
booking-7cb98d94fc-2vswm   Running   worker
booking-7cb98d94fc-qcr4x   Pending   <none>
booking-7cb98d94fc-rj7pr   Running   worker2

0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 node(s) didn't match pod topology spread
constraints.
```

The third Pod waits for ever. The rule is applied correctly, but to **three** nodes. The control plane node
counts as a place too, and it holds zero copies, because its taint keeps them away. Placing a second copy
on a worker would make the difference two.

By default the constraint does not look at taints. One line (stable since 1.33) tells it to leave out nodes that
the Pod cannot use:

```yaml
          nodeTaintsPolicy: Honor
```

[manifests/booking.yaml](manifests/booking.yaml) has that line and one more. During an update, old and new
Pods carry the same `app` label, so the old ones disturb the count. `matchLabelKeys` makes the constraint
count each version separately. The field is still beta, and on by default since 1.27:

```yaml
          matchLabelKeys:
            - pod-template-hash
```

```bash
kubectl apply -f lessons/12-scheduling/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl get pods -o wide
```

```text
booking-7944868f84-2nnx8   Running   worker2
booking-7944868f84-qbbhr   Running   worker
booking-7944868f84-qd45s   Running   worker2
booking-7944868f84-rpftf   Running   worker
```

In a real cluster, add a second constraint with `topologyKey: topology.kubernetes.io/zone`, a label that
cloud providers set, so that losing a whole zone does not take every copy.

`whenUnsatisfiable: ScheduleAnyway` turns the rule into a preference. Ask yourself what is worse: a copy in
the wrong place, or a copy that does not run. For most web apps, a badly placed copy is better than none.

### "Never two together": anti-affinity, and the update that blocks itself

Pod anti-affinity is stricter. [manifests/anti-affinity.yaml](manifests/anti-affinity.yaml) forbids two
booking Pods on one node:

```yaml
      affinity:
        podAntiAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            - topologyKey: kubernetes.io/hostname
              labelSelector:
                matchLabels:
                  app: booking
```

With two copies and two workers it fits exactly. Then we changed the image:

```bash
kubectl delete deployment booking
kubectl apply -f lessons/12-scheduling/manifests/anti-affinity.yaml
kubectl rollout status deployment/booking
kubectl set image deployment/booking booking=ferry/booking:v2
kubectl rollout status deployment/booking --timeout=20s
kubectl get pods -o wide
```

```text
error: timed out waiting for the condition

NAME                       READY   STATUS    AGE   NODE
booking-5485bd5c56-bc4z9   0/1     Pending   21s   <none>
booking-6c77cd89bc-5m4mv   1/1     Running   26s   worker
booking-6c77cd89bc-z9z9s   1/1     Running   26s   worker2
```

The update cannot finish, today or next week. A rolling update starts the new Pod **before** it stops an
old one (lesson 04). Both nodes already have a booking Pod, so the new one may not go anywhere, and the old
ones wait for it to become ready.

The way out is to let one copy go first:

```bash
kubectl patch deployment booking \
  -p '{"spec":{"strategy":{"rollingUpdate":{"maxSurge":0,"maxUnavailable":1}}}}'
kubectl rollout status deployment/booking
```

It finished within seconds. The price is one copy less during each update. A better plan is to have at
least one more node than copies, or to use a spread constraint, which allows two on a node when it must.
Reserve strict anti-affinity for programs that truly cannot share a node.

The friendly opposite, `podAffinity`, puts a Pod **near** another, for example a cache in the same zone as
the app that uses it. Use it sparingly, because every such rule removes choices.

## When there is not enough room: priority

By default all Pods are equal, and whoever comes first gets the space. If some work matters more, say so
with a **PriorityClass**. [manifests/priorities.yaml](manifests/priorities.yaml) defines two:

```yaml
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: ferry-customers
value: 100000
---
apiVersion: scheduling.k8s.io/v1
kind: PriorityClass
metadata:
  name: ferry-background
value: 1000
preemptionPolicy: Never      # waits its turn, never pushes others out
```

To see it work we need a full cluster. Filling your CPU would depend on your machine, so we invent
something to run out of. A node can advertise any countable thing as an **extended resource**. We give each
worker two berths:

```bash
kubectl delete deployment booking
kubectl delete pod must rather
for node in "$FIRST" "$SECOND"; do
  kubectl patch node "$node" --subresource=status --type=merge \
    -p '{"status":{"capacity":{"ferry.example/berth":"2"}}}'
done
sleep 15      # the kubelet copies the number to "allocatable" a little later
kubectl apply -f lessons/12-scheduling/manifests/priorities.yaml -f lessons/12-scheduling/manifests/reports.yaml
kubectl rollout status deployment/reports
```

Four report Pods with low priority now take all four berths. To make it interesting, protect them with a
**PodDisruptionBudget** that says all four must stay:

```bash
kubectl create poddisruptionbudget reports --selector=app=reports --min-available=4
kubectl get poddisruptionbudget
```

```text
NAME      MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
reports   4               N/A               0                     2s
```

Zero disruptions allowed. Now the check-in service arrives, with priority `ferry-customers`:

```bash
kubectl apply -f lessons/12-scheduling/manifests/checkin.yaml
kubectl wait --for=condition=Ready pod/checkin --timeout=60s
kubectl get pods -o wide
kubectl get events --field-selector involvedObject.name=checkin
kubectl get events --field-selector reason=Preempted
kubectl get events --field-selector reason=FailedScheduling | grep reports
```

```text
NAME                       READY   STATUS      AGE   NODE
checkin                    1/1     Running     1s    worker2
reports-69bc4fb5c8-4d6h8   0/1     Pending     1s    <none>
reports-69bc4fb5c8-f4q89   1/1     Running     2s    worker
reports-69bc4fb5c8-fs2mr   0/1     Completed   2s    worker2
reports-69bc4fb5c8-lgfvg   1/1     Running     2s    worker2
reports-69bc4fb5c8-v2sd7   1/1     Running     2s    worker

checkin                    2 Insufficient ferry.example/berth. preemption: found a potential placement
                           for pod on node worker2, preempting 1 victims
reports-69bc4fb5c8-fs2mr   Preempted by pod 1dc82557-... on node worker2
reports-69bc4fb5c8-4d6h8   2 Insufficient ferry.example/berth. preemption: not eligible due to
                           preemptionPolicy=Never.
```

Check-in was running after about a second. One report was removed, **although its budget allowed none**. This
is documented behaviour: when it preempts, the scheduler tries to respect budgets, but if it finds no other
way it goes ahead. A budget is not armour against more important work.

Then we repeated it without the priority class. `checkin` had priority 0, the default, which is **lower**
than the reports' 1000. It stayed `Pending` with `No preemption victims found`. So once you give
background work a class, everything without a class may be less important than it. Give the important apps a
class first, or set the background class to a negative value.

Some practical points:

- The removed Pod gets its normal time to stop. If your reports need five minutes to finish, check-in waits
  five minutes.
- Anyone who may create Pods can use any PriorityClass. In a shared cluster, limit the high ones with a
  ResourceQuota.
- The classes `system-cluster-critical` and `system-node-critical` belong to Kubernetes itself.

## Nobody tidies up

The scheduler decides once. So what happens after maintenance? Close `worker2` for new Pods (this is called
**cordon**), remove the booking Pods from it, and open it again:

```bash
kubectl delete deployment reports
kubectl apply -f lessons/12-scheduling/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl cordon "$SECOND"
kubectl delete pod -l app=booking --field-selector spec.nodeName="$SECOND"
kubectl rollout status deployment/booking
kubectl uncordon "$SECOND"
sleep 20
kubectl get pods -l app=booking -o wide
```

```text
booking-7944868f84-ll26t   Running   worker
booking-7944868f84-qrjfh   Running   worker
booking-7944868f84-v5b5w   Running   worker
booking-7944868f84-x8csx   Running   worker
```

All four copies are on one node, and the other is empty. It stays like that, because no Pod is waiting for
a decision. Even a strict spread constraint does not help: it applies when a Pod is placed.

The simplest cure is a rolling restart, which creates new Pods and so new decisions:

```bash
kubectl rollout restart deployment/booking
kubectl rollout status deployment/booking
sleep 10
kubectl get pods -l app=booking -o wide
```

```text
booking-945f46fd-78lh8   Running   worker
booking-945f46fd-dnsr4   Running   worker2
booking-945f46fd-dsvlt   Running   worker
booking-945f46fd-j68f2   Running   worker2
```

In larger clusters the [descheduler](https://github.com/kubernetes-sigs/descheduler) does this on a
schedule. It is a separate project. It finds Pods that would be placed differently today, for example
because they break a spread rule or sit on an overfull node, and evicts them. The normal scheduler then
chooses a new node. Start it in its dry-run mode, and only for apps that cope well with losing a Pod.

## Permission to disturb: PodDisruptionBudget

There are two kinds of trouble. Some you cannot refuse: a machine dies. Some you can: a colleague wants to
empty a node, or the descheduler wants to move a Pod. The second kind is called a **voluntary disruption**,
and a PodDisruptionBudget is your say in it. [manifests/pdb.yaml](manifests/pdb.yaml):

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget
metadata:
  name: booking
spec:
  maxUnavailable: 1                          # at most one copy down on purpose
  unhealthyPodEvictionPolicy: AlwaysAllow    # a broken Pod may always be removed
  selector:
    matchLabels:
      app: booking
```

Well-behaved tools do not delete Pods. They ask for an **eviction**, and the API server checks the budget.
Ask for two evictions, one directly after the other:

```bash
kubectl apply -f lessons/12-scheduling/manifests/pdb.yaml
sleep 3
evict() {
  echo "{\"apiVersion\":\"policy/v1\",\"kind\":\"Eviction\",\"metadata\":{\"name\":\"$1\"}}" |
    kubectl create --raw "/api/v1/namespaces/lesson-12/pods/$1/eviction" -f -
}
read -r ONE TWO <<<"$(kubectl get pods -l app=booking -o jsonpath='{.items[0].metadata.name} {.items[1].metadata.name}')"
evict "$ONE"
evict "$TWO"
```

```text
{"kind":"Status","apiVersion":"v1","status":"Success","code":201}

Error from server (TooManyRequests): Cannot evict pod as it would violate the pod's disruption budget.
```

The second must wait until the first Pod has been replaced and is ready. That single rule is what makes it
safe to empty nodes in front of your users, and lesson 21 is built on it.

What a budget does **not** do:

- It does not stop `kubectl delete pod`. We deleted the second Pod with no objection.
- It does not stop a node from failing, a rolling update of your own, or preemption.
- It does not create copies. A budget on an app with one replica only makes the node impossible to empty.

## Design guidance

- **Start with requests.** Everything the scheduler does depends on them. Wrong requests make every other
  rule useless.
- **Spread by default.** Give each important Deployment a spread constraint with `nodeTaintsPolicy: Honor`,
  and `matchLabelKeys` (beta) with `pod-template-hash`.
- **Prefer wishes to rules.** Each `required` or `DoNotSchedule` is a way to be `Pending` at a bad moment.
  Use a rule only if running in the wrong place is worse than not running.
- **Reserve nodes with a taint and a label together.**
- **Use few priority levels.** Two or three are enough: customers, normal, background.
- **Give every app with two or more copies a budget** of `maxUnavailable: 1`.
- **Do not set `spec.nodeName` yourself.** It skips the scheduler and all of its checks.

> **Newer than this lesson:** training jobs often need all of their Pods at once or none. Kubernetes 1.38
> has workload-aware scheduling for that (beta, and off unless you turn it on). Lesson 23 uses it.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `Insufficient cpu` while nodes look idle | Requests are reserved, not used | Correct the requests (lesson 08) |
| Last copy `Pending` with a spread rule | A tainted node counts as an empty place | `nodeTaintsPolicy: Honor` |
| An update never finishes, new Pod `Pending` | Strict anti-affinity and no spare node | `maxSurge: 0`, more nodes, or a spread constraint |
| Pods with a toleration run on ordinary nodes | A toleration permits, it does not attract | Add a node selector |
| All copies on one node after maintenance | Pods are never moved | `kubectl rollout restart` |
| Important Pod `Pending`, reports keep running | It has no PriorityClass, so its priority is 0 | Give it one |
| `existing toleration can not be modified` | Placement fields of a Pod are fixed | Change the Deployment, or recreate the Pod |

## Break it, then fix it

Prepare a node with a fast disk that is reserved for reports, then start the night report:

```bash
kubectl label node "$SECOND" disk=ssd
kubectl taint node "$SECOND" dedicated=reports:NoSchedule
kubectl apply -f lessons/12-scheduling/manifests/broken.yaml
kubectl describe pod night-report
```

```text
0/3 nodes are available: 1 node(s) didn't match Pod's node affinity/selector, 2 node(s) had untolerated taint(s).
```

The Pod asks for the fast disk **and** has a toleration for `dedicated`. Why does it not run?

<details>
<summary>Hint</summary>

Account for all three nodes. One of the two tainted nodes is the control plane. Which is the other, and what
exactly does its taint say? Compare it with the Pod letter by letter.

</details>

<details>
<summary>Solution</summary>

`kubectl describe node "$SECOND"` shows `Taints: dedicated=reports:NoSchedule`. The toleration has
`value: report`, without the `s`. With `operator: Equal` the value must match exactly, so the taint is not
tolerated.

You cannot repair it in place: an existing toleration of a Pod cannot be changed. Delete the Pod and create it again
with the right value:

```bash
kubectl delete pod night-report
sed 's/value: report$/value: reports/' lessons/12-scheduling/manifests/broken.yaml | kubectl apply -f -
kubectl wait --for=condition=Ready pod/night-report
```

With `operator: Exists` and no value, this mistake could not have happened.

</details>

## The story so far

The booking service now runs on more than one node, gives way to nobody but more important work, and allows
one copy at a time to be moved. What it cannot do yet is change its size. When the summer sale begins, four
copies are still four copies. Lesson 13 changes that.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Spread as a rule | A guaranteed spread | Pods that wait when it cannot be kept |
| Spread as a wish | Pods always start | Sometimes they share a node |
| Strict anti-affinity | Never two together | At least one spare node, or fewer copies during updates |
| Reserved nodes | No noisy neighbours | Idle capacity you pay for |
| Priority and preemption | Important work starts at once on a full cluster | Less important work is interrupted |
| Descheduler | The cluster stays balanced | More restarts |

## Check yourself

**1. A Pod is `Pending` with `2 Insufficient memory`. `kubectl top nodes` shows plenty of free memory. Who is right?**

<details>
<summary>Answer</summary>

Both. `top` shows use, the scheduler counts requests. The memory is reserved by Pods that do not use it all.
Lower their requests, or add a node.

</details>

**2. Three copies, two workers, one control plane, `maxSkew: 1` per node as a rule. Why is one Pod `Pending`?**

<details>
<summary>Answer</summary>

The control plane counts as a place with zero copies. A second copy on a worker would make the difference
two. Set `nodeTaintsPolicy: Honor`, so that nodes with untolerated taints are not counted.

</details>

**3. You taint a node for the database and give the database a toleration. It starts on another node. Why?**

<details>
<summary>Answer</summary>

The toleration only allows it on the tainted node. All other nodes are still allowed. Add a node selector for
a label on that node.

</details>

**4. You remove the label `disk=ssd` from a node. What happens to the Pods that required it?**

<details>
<summary>Answer</summary>

Nothing, until they are replaced. Placement rules are ignored during execution. Their replacements will be
`Pending` if no other node has the label.

</details>

**5. Your batch app has a budget with `minAvailable` equal to its number of copies. Is it safe from being stopped?**

<details>
<summary>Answer</summary>

No. It is protected from polite evictions only. A failing node, a plain delete and preemption by a Pod with a
higher priority all ignore it.

</details>

**6. A node returns after repair. Everyone expects the load to spread again. Will it?**

<details>
<summary>Answer</summary>

Not by itself. The scheduler only places new Pods. Restart the Deployments, or run a descheduler.

</details>

## Key points

- Filter removes impossible nodes, score ranks the rest, and the decision is made once.
- The `Pending` message accounts for every node. Read it to the end.
- Labels attract, taints repel, and a toleration is only a pass.
- Spread constraints count tainted nodes unless you say `Honor`.
- Strict anti-affinity without a spare node blocks updates.
- Priority decides who gives way. A disruption budget does not protect against it.
- Running Pods are never moved. Restart them if you want a new decision.

## Clean up

```bash
kubectl label node "$SECOND" disk-
kubectl taint node "$SECOND" dedicated-
for node in "$FIRST" "$SECOND"; do
  kubectl patch node "$node" --subresource=status --type=json \
    -p '[{"op":"remove","path":"/status/capacity/ferry.example~1berth"}]'
done
kubectl delete -f lessons/12-scheduling/manifests/priorities.yaml
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-12
```

To check everything in this lesson automatically: `bash lessons/12-scheduling/verify.sh`

## Read more

- [Kubernetes scheduler](https://kubernetes.io/docs/concepts/scheduling-eviction/kube-scheduler/)
- [Assigning Pods to nodes](https://kubernetes.io/docs/concepts/scheduling-eviction/assign-pod-node/)
- [Topology spread constraints](https://kubernetes.io/docs/concepts/scheduling-eviction/topology-spread-constraints/)
- [Taints and tolerations](https://kubernetes.io/docs/concepts/scheduling-eviction/taint-and-toleration/)
- [Priority and preemption](https://kubernetes.io/docs/concepts/scheduling-eviction/pod-priority-preemption/)
- [Disruption budgets](https://kubernetes.io/docs/tasks/run-application/configure-pdb/)
