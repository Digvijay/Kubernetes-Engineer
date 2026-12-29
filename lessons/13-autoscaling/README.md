# 13. Autoscaling: as many Pods as the work needs

[Previous: Scheduling](../12-scheduling/README.md) | [Course home](../../README.md) | [Next: RBAC and identity](../14-rbac-identity/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster, internet needed once | **You need:** lessons 08 and 12

**After this lesson you can** let an app grow and shrink with its load, predict how many Pods the
autoscaler will ask for, explain why it reacts late, avoid the change to a file that quietly removes
most of your Pods, and choose between more Pods, bigger Pods and more nodes.

## In plain words

A soup stall at a weekly market has one long counter with room for ten cooks. On a quiet morning two are
enough. Every so often the owner walks along the counter and looks at how hard each cook is working. She has
a rule: a cook should be busy about seventy per cent of the time. Busier than that, and the queue grows with
the next group of visitors. Much less, and she pays people to stand around.

If the cooks are twice as busy as they should be, she calls in twice as many. When the rush is over she
does not send people home at once, because the next bus may arrive in three minutes. She waits a while, and
only if it stays quiet does the counter shrink.

Two things limit her. She only sees what is happening when she walks past, so the first customers of a rush
always wait. And more cooks do not help if there is no more counter to stand at.

## Words you will meet

| Word | Meaning |
|---|---|
| Horizontal scaling | Changing the number of Pods |
| Vertical scaling | Changing how much CPU and memory each Pod has |
| HorizontalPodAutoscaler (HPA) | The object, and the control loop, that changes the number of Pods |
| metrics-server | An add-on that collects current CPU and memory use from every node |
| Utilisation | Use as a percentage of the **request**, not of the node |
| Stabilisation window | How long the autoscaler looks back before it removes Pods |
| VerticalPodAutoscaler (VPA) | An add-on that recommends or sets requests |
| Node autoscaler | A program that adds and removes nodes |

## The problem

The booking service runs with four copies. In February two would do. On the first day of the summer
timetable, ten are not enough, and by the time somebody notices and types `kubectl scale`, customers have
gone elsewhere. Running ten all year works, and wastes money for eleven months.

You want the number to follow the work.

## How it works

![The autoscaler as a loop. 1: the kubelet on each node measures its Pods. 2: metrics-server collects this every 15 seconds. 3: the autoscaler compares the average with the target every 15 seconds. 4: it writes a new number of replicas to the Deployment. 5: the scheduler places the new Pods, or, if there is no room, they stay Pending until a node autoscaler adds a node.](images/scaling-loop.png)

### First, something has to measure

A new cluster does not know how busy its Pods are:

```bash
kubectl top nodes
```

```text
error: Metrics API not available
```

**metrics-server** fills this gap. It asks every kubelet for current use and offers the answer through the
Kubernetes API. It keeps only the latest values, so it is not a monitoring system (lesson 17). Install a
fixed version:

```bash
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.2/components.yaml
sleep 50
kubectl -n kube-system get pods -l k8s-app=metrics-server
kubectl -n kube-system logs deployment/metrics-server | grep -m1 x509
```

On a kind cluster it starts and never becomes ready:

```text
NAME                             READY   STATUS    RESTARTS   AGE
metrics-server-77757fcd5-6h8d6   0/1     Running   0          50s
```

Its log says why:

```text
"Failed to scrape node" err="Get \"https://172.19.0.12:10250/metrics/resource\": tls: failed to verify
certificate: x509: cannot validate certificate for 172.19.0.12 because it doesn't contain any IP SANs"
```

metrics-server connects to each kubelet over TLS and wants proof that it is talking to the right machine.
In a kind cluster each kubelet has made its own certificate, signed by itself and without its IP address, so
there is no proof. For a practice cluster we tell metrics-server not to check:

```bash
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p '[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
```

**Do not copy that flag into production.** Without the check, anyone who can stand between the two can
pretend to be a node. There, give the kubelets certificates signed by the cluster
([how](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/#kubelet-serving-certs)).
Managed clusters usually bring a working metrics-server.

Wait for the new Pod, and then for its first measurements. In our run that took about 20 seconds:

```bash
kubectl -n kube-system rollout status deployment/metrics-server
until kubectl top nodes >/dev/null 2>&1; do sleep 3; done
kubectl top nodes
```

```text
NAME            CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
control-plane   302m         2%       962Mi           3%
worker          41m          0%       248Mi           0%
worker2         165m         1%       282Mi           0%
```

### Then, a target

[manifests/hpa.yaml](manifests/hpa.yaml):

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: booking
spec:
  scaleTargetRef:              # what to scale
    apiVersion: apps/v1
    kind: Deployment
    name: booking
  minReplicas: 2
  maxReplicas: 10
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70      # per cent of the request
```

And the part of [manifests/booking.yaml](manifests/booking.yaml) it depends on:

```yaml
spec:
  # No "replicas" here: the autoscaler owns that number.
  ...
          resources:
            requests:
              cpu: 200m
```

Seventy per cent of 200m is 140m. So the autoscaler tries to keep each Pod at 140 thousandths of a CPU on
average. Its calculation is one line:

```text
wanted = round up ( current Pods x measured utilisation / target utilisation )
```

If the result is within ten per cent of what is running now, it does nothing, so that small changes do not
cause constant movement.

### Watch it react

```bash
kubectl create namespace lesson-13
kubectl config set-context --current --namespace lesson-13
kubectl apply -f lessons/13-autoscaling/manifests/booking.yaml -f lessons/13-autoscaling/manifests/hpa.yaml
```

Wait until `kubectl get hpa` shows a percentage instead of `<unknown>`:

```bash
until kubectl get hpa booking | grep 'cpu: [0-9]'; do sleep 5; done
```

Then start
[manifests/load.yaml](manifests/load.yaml). Five clients keep asking for `/work?ms=50`, which makes the app
calculate for 50 ms, and pause for 0.2 seconds in between. The script prints a line for every change:

```bash
kubectl apply -f lessons/13-autoscaling/manifests/load.yaml
bash lessons/13-autoscaling/watch-scaling.sh lesson-13 150
```

```text
 seconds       cpu  desired  ready
       0        0%        2      2
      16       24%        2      2
      31      139%        4      2
      34      139%        4      3
      36      139%        4      4
      46       98%        4      4
      63       82%        4      4
      77       68%        4      4
```

Check the calculation: 2 x 139 / 70 = 3.97, rounded up to 4. With four Pods the average settles at 68 per
cent, close to the target. Your numbers will differ. On our shared machine, other runs settled between three and
six Pods.

Now look at the first column. For **31 seconds** nothing happened, while the two Pods were already
overloaded. An earlier run took 39 seconds to the first decision and 69 until all four were ready. The delays
add up: metrics-server measures every 15 seconds, the autoscaler looks every 15 seconds, and a new Pod has to
start and become ready. Our app starts at once. One that needs a minute to warm up adds that minute.

**An autoscaler reacts to load, it does not foresee it.** The space between the target and 100 per cent has
to carry you through that first half minute. That is why 70 is a better target than 95.

### And back down

```bash
kubectl delete deployment load
bash lessons/13-autoscaling/watch-scaling.sh lesson-13 400
```

```text
 seconds       cpu  desired  ready
       1       69%        4      4
       9       56%        4      4
      23       17%        4      4
      41        1%        4      4
      72        0%        4      4
     312        0%        2      2
```

The Pods were idle after 41 seconds and stayed for more than four minutes. This is the **stabilisation
window**. Before it removes Pods, the autoscaler looks at everything it wanted during the last 300 seconds
and uses the highest number. One busy moment in that time is enough to keep the Pods. You can change it:

```yaml
spec:
  behavior:
    scaleDown:
      stabilizationWindowSeconds: 60
      policies:
        - type: Pods
          value: 1                # remove at most one Pod ...
          periodSeconds: 60       # ... per minute
```

There is a `scaleUp` part as well. Its default has no waiting time and allows the number of Pods to double,
or to grow by four if that is more, every 15 seconds. Slow down, fast up is a good default: an unused Pod
costs a little, a missing one costs customers.

## The request is half of the formula

Utilisation is a percentage **of the request**. The same work can therefore look calm or desperate, depending
on a number that you typed. We kept the load as it was and changed only the request:

| CPU request | One Pod's target | Pods | Shown as |
|---|---|---|---|
| 200m | 140m | 4 | 62% / 70% |
| 50m | 35m | 10, the maximum | 140% / 70% |

With the small request the autoscaler wanted even more and was stopped by `maxReplicas`. The Pods were not
overloaded at all: they used about 70m each on a node with plenty of CPU. The autoscaler can only believe what
you told it.

And with no request there is nothing to take a percentage of:

```text
NAME      TARGETS              MINPODS   MAXPODS   REPLICAS
booking   cpu: <unknown>/70%   2         10        2

failed to get cpu utilization: missing request for cpu in container booking of Pod booking-8588dfb8b8-9qbfr
```

The app stays at its current size, however busy it gets. `<unknown>` in that column means that autoscaling is
switched off, and it should worry you. Measure first, then set requests, then autoscale (lesson 08).

## The file that removed our Pods

An autoscaler and a YAML file may disagree about who owns the number of Pods. We had four busy Pods and
applied the Deployment again from a file that still said `replicas: 2`, as any release pipeline would:

```text
4 s after apply     spec=2  ready=2
8 s                 spec=4  ready=2
12 s                spec=4  ready=4
```

Half of the Pods were stopped in the middle of the load, and the autoscaler had to build them up again. This
happens at **every** release, and always looks like a random slow moment.

The rule is to leave `replicas` out of the file. But the day you remove it has a trap of its own. We deleted
that line from the file and applied it:

```text
NAME      READY   UP-TO-DATE   AVAILABLE   AGE
booking   1/1     1            1           22m
```

**One Pod.** `kubectl apply` saw that the field had been in the previous file and is not in the new one, so it
removed the field, and the default for a missing `replicas` is 1. The autoscaler brought it back to two at its
next look. With forty Pods at noon, that would be an outage.

The file of this lesson never had the line, so you have nothing to do here. In a project where the file still has
it, tell `apply` that it never owned the field **before** you remove it from the file. This opens an editor:

```text
kubectl apply edit-last-applied deployment/NAME     # delete the "replicas" line, then save
```

The documentation describes
[this and the server-side variant](https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/#migrating-deployments-and-statefulsets-to-horizontal-autoscaling).
Or do it at a time when one Pod is enough.

## When CPU is the wrong thing to watch

CPU works for apps that calculate. Many apps mostly wait: for a database, for another service, for a queue. A
worker with 10,000 messages waiting may use five per cent CPU. Its autoscaler would remove Pods.

An HPA can use other numbers. Each comes from its own API, and only the first is provided by metrics-server:

| Source | Example | Who provides it |
|---|---|---|
| `Resource`, `ContainerResource` | CPU or memory of the Pods | metrics-server |
| `Pods`, `Object` (custom metrics) | Requests per second for each Pod | An adapter for your monitoring system |
| `External` | Messages waiting in a cloud queue | An adapter, or KEDA |

With several metrics, the autoscaler calculates a number for each and takes the **highest**.

**Memory** is allowed and rarely useful. Many programs keep memory they no longer need, so the average does not
fall when you add Pods, and the app never shrinks.

**KEDA** ([keda.sh](https://keda.sh/), a separate CNCF project) is the usual way to scale on events. It knows
dozens of sources, such as message queues, databases and timetables, and creates and feeds an HPA for you.

An HPA can also go down **to zero** Pods, if it uses an object or external metric. This is beta and on by
default since Kubernetes 1.37. It does not work with CPU, because an app with no Pods has no CPU use to
measure:

```text
The HorizontalPodAutoscaler "booking" is invalid: spec.metrics: Forbidden: must specify at least one Object
or External metric to support scaling to zero replicas
```

## Bigger instead of more

Some programs cannot be split over more Pods, and many have wrong requests. That is **vertical** scaling.

### Change a running Pod

CPU and memory of a running container can be changed without a restart. This **in-place resize** is stable
since 1.35. It has its own subresource, so a normal patch is refused and this one works:

```bash
POD=$(kubectl get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
kubectl patch pod "$POD" --subresource resize \
  -p '{"spec":{"containers":[{"name":"booking","resources":{"requests":{"cpu":"100m"},"limits":{"cpu":"100m"}}}]}}'
```

We did this to a Pod under load, and looked at what the Linux kernel enforces:

| | Before | After |
|---|---|---|
| `cpu.max` of the container | `max` (no limit) | `10000 100000`, which is 10 ms in every 100 ms |
| CPU used | 167m | 71m |
| Restarts | 0 | 0 |

If the node has no room, the request is kept and tried again later. The Pod keeps running with its old values
and says so:

```text
PodResizePending  Deferred  Node didn't have enough resource: cpu, requested: 11950, used: 430, capacity: 12000
```

Since 1.38 the scheduler can help such a Pod (beta, on by default): it may remove Pods with a **lower priority** from
that node to make room, as it does for new Pods (lesson 12). In our test all Pods had the same priority, so nobody
had to go.

This changes **one Pod**. The Deployment does not know, and the replacement of that Pod has the old values
again. Use it for an emergency, and then change the Deployment.

### Let something recommend the numbers

The **VerticalPodAutoscaler** is an add-on from the Kubernetes autoscaler project. It watches real use and
suggests requests. Install version 1.8.1 with its Helm chart, apply
[manifests/vpa.yaml](manifests/vpa.yaml) and start the load again:

```bash
helm install vpa vertical-pod-autoscaler --repo https://kubernetes.github.io/autoscaler --version 0.18.0 \
  --namespace vpa --create-namespace --wait
kubectl apply -f lessons/13-autoscaling/manifests/vpa.yaml -f lessons/13-autoscaling/manifests/load.yaml
sleep 105      # the first recommendation needs a minute or two
kubectl get vpa
kubectl delete deployment load
```

```text
NAME      MODE   CPU    MEM     PROVIDED   AGE
booking   Off    323m   250Mi   True       105s
```

The CPU number is reasonable: the two Pods were using 265m and 286m. The memory number is not. The app uses
**6 MiB**, and the add-on recommends forty times as much, because it never goes below a minimum of about 250
MB for a Pod unless you change that setting. A recommendation is a suggestion from a program that does not know
your app. Read it before you follow it.

`updateMode` decides what happens with the numbers:

| Mode | Effect |
|---|---|
| `Off` | Only recommends. The best place to start |
| `Initial` | Sets requests when a Pod is created |
| `Recreate` | Also evicts Pods whose requests are far off |
| `InPlaceOrRecreate` | Tries an in-place resize first, and evicts if that fails |
| `InPlace` | Only resizes in place, never evicts, and tries again later. Alpha: needs the add-on's `InPlace` feature gate |

**Do not let a VPA and an HPA both act on CPU** for the same app. The VPA raises the request, so utilisation
falls, so the HPA removes Pods, so each remaining Pod is busier, so the VPA raises the request again. Use the
VPA in `Off` mode next to an HPA, or let the HPA use a different metric.

## More counter: scaling the nodes

Neither autoscaler creates capacity. When the nodes are full, new Pods are `Pending` with `Insufficient cpu`
(lesson 12), and that is the signal for a third one, the **node autoscaler**. It looks for Pods that cannot be
placed, works out which new node would hold them, and orders it from the cloud. Later it removes nodes whose
Pods fit elsewhere. Our cluster is made of containers on your computer, so there is nothing to order here.
Lesson 24 explains what a managed cluster offers for this.

| | Cluster Autoscaler | Karpenter |
|---|---|---|
| Chooses from | Groups of identical nodes that you prepared | Any machine type that meets your conditions |
| Cloud support | Many providers | Fewer, AWS and Azure among them |
| Also does | Only scaling | Replaces old nodes and rolls out new node images |

Both look at **requests**, never at real use. Pods that request too much make you buy nodes you do not need.
Pods that request too little never trigger a new node, and are slow together on a full one.

A new node takes minutes, not seconds. Teams that cannot wait keep a few Pods with a very low priority and
large requests running, which do nothing. When real Pods need the room, the scheduler removes the idle ones at
once (lesson 12), and they in turn make the node autoscaler order the next node.

## Design guidance

- **Set honest requests first.** All three autoscalers calculate with them.
- **Choose the target from your delay.** The longer an app needs to start, the lower the target must be. Start
  with 60 to 70 per cent.
- **Keep `minReplicas` at 2 or more** for anything people depend on, so that one lost node is not an outage.
- **Set `maxReplicas` with the neighbours in mind.** Fifty Pods with ten database connections each are 500
  connections. Autoscaling moves the bottleneck, and it can move it to something worse.
- **Leave `replicas` out of the file** of anything that has an autoscaler.
- **Make Pods good at stopping** (lesson 07). They now come and go all day.
- **For known peaks, scale before they come.** Raise `minReplicas` in the morning, or use KEDA with a timetable.

Not everything should be autoscaled. A database, or an app that always has the same work, is better with a
fixed size and an alert.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `cpu: <unknown>/70%` | No metrics-server, or a container without a CPU request | `kubectl describe hpa`, read the events |
| metrics-server `0/1`, `x509` in its log | It cannot verify the kubelets | Kubelet certificates, or the flag on a practice cluster |
| Fewer Pods after each release | The file contains `replicas` | Remove it, carefully |
| Always at `maxReplicas`, Pods not really busy | The request is too small | Raise the request |
| Pods come and go all the time | Window too short, or load in waves | Longer window, or higher minimum |
| New Pods are `Pending` | The nodes are full | Node autoscaler, or smaller requests |
| More Pods, but not faster | The database or another service is the limit | Measure there first |

## Break it, then fix it

```bash
kubectl apply -f lessons/13-autoscaling/manifests/broken.yaml
sleep 60
kubectl get hpa tickets
```

After a minute the target still says `<unknown>`, although the `tickets` container has a CPU request. Find the
cause. There are two good ways to fix it.

<details>
<summary>Hint</summary>

`kubectl describe hpa tickets` names a container. Is it the one you were looking at?

</details>

<details>
<summary>Solution</summary>

The Pod has a second container, `log-shipper`, without a CPU request:
`missing request for cpu in container log-shipper`. The utilisation of a Pod needs the request of **every**
container.

Either give the helper a request, which you should do anyway, or measure only the container that matters:

```yaml
  metrics:
    - type: ContainerResource
      containerResource:
        name: cpu
        container: tickets
        target:
          type: Utilization
          averageUtilization: 70
```

The second way has another advantage. A helper that is always idle or always busy no longer distorts the
average.

</details>

## The story so far

The booking service now follows its load, within limits you chose, and you know what happens during the first
half minute of a rush. That completes the second part of the course: the app is configured, healthy, stored,
placed and scaled. So far, though, anyone who can reach the cluster may do anything in it. Part 3 starts with
who may do what.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Low CPU target | Room for sudden load | More Pods running all day |
| Long stabilisation window | Calm, no constant changes | Idle Pods for minutes |
| Custom or external metric | Scales on what customers feel | Another system that has to work |
| Scale to zero | Nothing to pay when idle | The first request waits for a Pod |
| VPA that acts by itself | Requests follow reality | Restarts, and surprises |
| Node autoscaler | You pay for what you use | New capacity takes minutes |

## Check yourself

**1. Four Pods run at 105% of a 70% target. How many does the autoscaler want?**

<details>
<summary>Answer</summary>

4 x 105 / 70 = 6.

</details>

**2. Load doubles in one second. When do the first new Pods help?**

<details>
<summary>Answer</summary>

After the next measurement, the next look by the autoscaler, and the start of the Pods. In our runs that was
30 to 70 seconds, with an app that starts at once. Until then the existing Pods carry the load.

</details>

**3. You halve the CPU request of an autoscaled app and change nothing else. What happens?**

<details>
<summary>Answer</summary>

Utilisation doubles on paper, so the autoscaler roughly doubles the number of Pods, although the work is the
same.

</details>

**4. Why does the app stay large for five minutes after the rush?**

<details>
<summary>Answer</summary>

The stabilisation window. The autoscaler uses the highest number it wanted during the last 300 seconds, so that
a short pause does not remove Pods that are needed a moment later.

</details>

**5. A worker reads from a queue. The queue grows, and the autoscaler does nothing. Why, and what would you use?**

<details>
<summary>Answer</summary>

It watches CPU, and the worker is mostly waiting. Scale on the length of the queue with an external metric, most
easily with KEDA.

</details>

**6. A colleague resizes a Pod in place during an incident. What do you do the next morning?**

<details>
<summary>Answer</summary>

Put the new values in the Deployment's file. The resize belongs to that one Pod and is lost when it is replaced.

</details>

## Key points

- The autoscaler wants: Pods x measured / target, rounded up.
- Utilisation is a percentage of the request. No request, no autoscaling.
- It reacts after half a minute or more. Leave room for that.
- Up fast, down slowly, and both can be tuned.
- Do not keep `replicas` in the file, and take care on the day you remove it.
- More Pods, bigger Pods and more nodes are three separate autoscalers. All of them trust your requests.

## Clean up

```bash
helm uninstall vpa --namespace vpa         # only if you installed it
kubectl delete namespace vpa --ignore-not-found
kubectl delete crd verticalpodautoscalers.autoscaling.k8s.io \
  verticalpodautoscalercheckpoints.autoscaling.k8s.io --ignore-not-found
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-13
kubectl delete -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.9.2/components.yaml
```

To check everything in this lesson automatically: `bash lessons/13-autoscaling/verify.sh`

## Read more

- [Horizontal Pod autoscaling](https://kubernetes.io/docs/concepts/workloads/autoscaling/horizontal-pod-autoscale/)
- [Vertical Pod autoscaling](https://kubernetes.io/docs/concepts/workloads/autoscaling/vertical-pod-autoscale/)
- [Resize a running container](https://kubernetes.io/docs/tasks/configure-pod-container/resize-container-resources/)
- [Node autoscaling](https://kubernetes.io/docs/concepts/cluster-administration/node-autoscaling/)
- [metrics-server](https://github.com/kubernetes-sigs/metrics-server)
