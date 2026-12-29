# 23. AI workloads: devices, gangs and models

[Previous: CRDs, operators and policy](../22-crds-operators-policy/README.md) | [Course home](../../README.md) | [Next: AKS](../24-aks/README.md)

**Time:** 90 to 120 minutes | **Runs on:** the course cluster, plus a second one that this lesson creates | **You need:** lessons 08, 10 and 12

**After this lesson you can** explain what makes AI workloads hard to schedule, give Pods a device with
Dynamic Resource Allocation, share or split one, start a training run all-or-nothing, and say for every
feature whether it is alpha, beta or stable in Kubernetes v1.38.

**There is no GPU in this lesson.** The devices are pretend: an example driver from the Kubernetes project
advertises them, and hands each container some environment variables instead of hardware. Everything you see
the scheduler do is real. Nothing here says anything about the speed of a model.

## In plain words

A sailing club owns four racing boats. They are the most expensive things it has, and everybody wants them.

The old booking desk had a board that said *boats free: 3*. You asked for one and were given one. You could
not ask for a boat with a deep keel, two beginners could not share a large one, and the board knew nothing
about what any boat was like.

The new desk keeps a card for each boat: length, seats, condition. You describe what you need, and the desk
finds a match. Two pairs may share a boat with four seats.

Then there is the relay race. A team needs four boats at the same moment. Suppose it takes the three that
are free and waits on the water for the fourth. Nobody races, and nobody else can sail either. A sensible desk
gives a relay team all four boats or none, and lets a single sailor go out meanwhile.

## Words you will meet

| Word | Meaning |
|---|---|
| Accelerator, device | Special hardware attached to a node; for AI usually a GPU |
| Device plugin | The older way to offer devices: a node reports a number |
| Dynamic Resource Allocation (DRA) | The newer way: each device is described, and Pods claim what they need |
| ResourceSlice | An object in which a driver lists the devices of a node |
| ResourceClaim | A request for devices, and, once granted, the record of which ones |
| DeviceClass | A named category of devices, set up by the driver or an administrator |
| Training | Producing a model, usually as a long batch job on many devices |
| Inference, serving | Using a finished model to answer requests |
| Gang scheduling | Placing a group of Pods all at once, or not at all |
| Quota | An upper limit on what one team may use |

## The problem

The ferry company wants two things: a nightly training run that forecasts demand, and a small language model
that answers questions about timetables. Both look like things you know, a Job and a Deployment. Four
differences make them hard:

- **The hardware is rare and expensive.** An idle CPU is a pity. An idle GPU is a bill.
- **Devices are not alike.** With CPU, any 500m is as good as another. A model that needs 40 GiB of GPU
  memory does not run on a 24 GiB card, however many of those are free.
- **Training is a team effort.** Workers exchange results after every step. With one missing, the others
  wait, and they wait while holding their devices.
- **Models are large.** Loading many gigabytes takes minutes, so starting one more copy is slow, and moving
  one is worse.

The scheduler of lesson 12 looks at one Pod at a time and counts resources. That is not enough for any of the
four.

## How it works: from a number to a description

**Device plugins** (stable since v1.26) are how most clusters offer GPUs today. A small program on each node
tells the kubelet "I have 4", and the node then lists `nvidia.com/gpu: 4` next to CPU and memory. A Pod asks for
a whole number:

```yaml
resources:
  limits:
    nvidia.com/gpu: 1
```

This is simple and it works. The number carries no information, though. Which model? How much memory? Can two
small Pods share one? People answered with node labels, one node pool for each GPU type, and settings hidden in
the plugin.

**Dynamic Resource Allocation** (stable since v1.34) replaces the number with a description:

![DRA in five steps. The driver publishes its devices in ResourceSlices. A Pod refers to a ResourceClaim that says what it needs. The scheduler matches claims to devices and records the choice. The kubelet and the driver prepare the device, and the container starts.](images/dra-flow.png)

It is the same idea as storage in lesson 09. A Pod does not name a disk, it makes a claim, and something
matches the claim to what exists.

### Try it without a GPU

The Kubernetes project publishes an
[example driver](https://github.com/kubernetes-sigs/dra-example-driver) for learning. Version 0.5.0 works on
v1.38 without changes:

```bash
helm upgrade --install dra-example-driver \
  oci://registry.k8s.io/dra-example-driver/charts/dra-example-driver --version 0.5.0 \
  --namespace dra-example-driver --create-namespace \
  --set kubeletPlugin.numDevices=2 --wait
bash lessons/23-ai-workloads/wait-for-devices.sh 4      # two on each worker
kubectl get resourceslices
kubectl get deviceclasses
```

```text
NAME                                         NODE             DRIVER            POOL             AGE
00000-gpu.example.com-ferry-worker-9h4nc     ferry-worker     gpu.example.com   ferry-worker     2m17s
00000-gpu.example.com-ferry-worker2-lblxg    ferry-worker2    gpu.example.com   ferry-worker2    2m13s

NAME              AGE
gpu.example.com   88s
```

One entry inside such a slice, shortened:

```yaml
- name: gpu-0
  attributes:
    model:
      string: LATEST-GPU-MODEL
    driverVersion:
      version: 1.0.0
  capacity:
    memory:
      value: 80Gi
    compute:
      value: "100"
```

Note where this is *not*: `kubectl describe node` does not list these devices. Look for slices.

### Claim a device

[manifests/one-gpu-each.yaml](manifests/one-gpu-each.yaml) holds a template for claims, and a Deployment that
uses it. Every Pod gets a claim of its own:

```yaml
apiVersion: resource.k8s.io/v1
kind: ResourceClaimTemplate
metadata:
  name: one-gpu
spec:
  spec:
    devices:
      requests:
        - name: gpu
          exactly:
            deviceClassName: gpu.example.com
            selectors:
              - cel:
                  expression: device.capacity["gpu.example.com"].memory.compareTo(quantity("40Gi")) >= 0
```

The selector is CEL, the language of lesson 22. You ask for "at least 40Gi", and no longer for a node pool that
happens to have such cards. In the Pod, `spec.resourceClaims` names the template, and each container that
needs the device lists it under `resources.claims`.

```bash
kubectl create namespace lesson-23
kubectl config set-context --current --namespace lesson-23
kubectl apply -f lessons/23-ai-workloads/manifests/one-gpu-each.yaml
kubectl rollout status deployment/model
kubectl scale deployment model --replicas=5
sleep 8
kubectl get pods
```

```text
NAME                     READY   STATUS    RESTARTS   AGE
model-654875f845-2x2t6   1/1     Running   0          8s
model-654875f845-fb2tx   0/1     Pending   0          8s
model-654875f845-l6tzb   1/1     Running   0          9s
model-654875f845-pgkk9   1/1     Running   0          8s
model-654875f845-vs92h   1/1     Running   0          9s
```

Two workers with two devices each serve four Pods. The fifth waits, with `2 cannot allocate all claims` in its
events. A granted claim records the exact device:

```yaml
status:
  allocation:
    devices:
      results:
        - device: gpu-1
          driver: gpu.example.com
          pool: ferry-worker2
```

And inside the container our pretend driver left `GPU_DEVICE_0=gpu-0`. A real driver would have made the device
itself visible there.

By default a waiting Pod does not push out another one to get its device, whatever its priority. Preemption
for DRA devices is alpha in v1.38.

### Split a device

Some devices can be cut into fixed parts. The driver then lists the parts *and* the whole, and says that they
draw on the same memory. This is called **partitionable devices**, stable in v1.38. We installed the driver
with one device per worker that can be used whole or in quarters:

```bash
kubectl delete -f lessons/23-ai-workloads/manifests/one-gpu-each.yaml
kubectl wait --for=delete pod -l app=model --timeout=60s
helm upgrade dra-example-driver \
  oci://registry.k8s.io/dra-example-driver/charts/dra-example-driver --version 0.5.0 \
  --namespace dra-example-driver --reset-values \
  --set kubeletPlugin.numDevices=1 --set kubeletPlugin.gpuPartitions=4 --wait
bash lessons/23-ai-workloads/wait-for-devices.sh 10     # on each worker: four quarters and the whole
kubectl apply -f lessons/23-ai-workloads/manifests/quarter-gpu.yaml   # two small models
kubectl rollout status deployment/small
kubectl apply -f lessons/23-ai-workloads/manifests/whole-gpu.yaml     # one large model
sleep 5
kubectl get pods -o wide
```

Two devices, and two small models that use a quarter each. That leaves one and a half devices free, so the
large model should fit. It did not:

The wait matters. `helm --wait` returns when the driver Pods run, which is a little before they have replaced
their lists of devices, and a claim made in between can be given a device that is about to disappear.

```text
NAME                    READY   STATUS    RESTARTS   AGE   NODE
large                   0/1     Pending   0          4s    <none>
small-bfb8d6459-249j5   1/1     Running   0          14s   ferry-worker
small-bfb8d6459-8dp4p   1/1     Running   0          14s   ferry-worker2
```

The scheduler spread the two small Pods over two nodes, which is good for a web service. Here it left three
quarters free on each device and a whole one nowhere. Remove one small model, and the large one starts, on the
device that has become whole again:

```bash
kubectl scale deployment small --replicas=1
kubectl wait --for=condition=Ready pod/large --timeout=60s
```

This is **fragmentation**, and it is the most common reason why a GPU cluster is "full" at half its load. The
answer is to pack small models together, with node affinity for a group of nodes that is reserved for them, or
with Pod affinity (lesson 12).

### Share a device

With **consumable capacity**, also stable in v1.38, there are no fixed parts. Unrelated claims each take an
amount, and the scheduler keeps the sum below what the device has:

```yaml
capacity:
  requests:
    memory: 30Gi
    compute: "30"
```

The exercise in this lesson uses it, including a trap that we fell into ourselves.

Kubernetes only does the bookkeeping here. Whether a Pod can really use no more than its 30Gi depends on the
driver and the hardware. Ask your vendor what is enforced before you let two teams share a card.

## Four workers or none

Now the training run. [manifests/training.yaml](manifests/training.yaml) is a Job with four workers. Each one
first waits until it can find the other three by name, as real training frameworks do, and only then starts.

For this part you need a second cluster, because **workload-aware scheduling is beta in v1.38 and switched
off by default**. The switches are in [gang-cluster.yaml](gang-cluster.yaml):

```yaml
featureGates:
  GenericWorkload: true      # the Workload and PodGroup APIs, and gang scheduling
  WorkloadWithJob: true      # spec.scheduling on a Job
runtimeConfig:
  scheduling.k8s.io/v1beta1: "true"
```

```bash
image=$(docker inspect ferry-control-plane --format '{{.Config.Image}}')
kind create cluster --name ferry-gang --image "$image" \
  --config lessons/23-ai-workloads/gang-cluster.yaml --wait 180s
kubectl create namespace lesson-23
kubectl config set-context --current --namespace lesson-23
kubectl patch node ferry-gang-worker --subresource=status --type=merge \
  -p '{"status": {"capacity": {"example.com/gpu": "3"}}}'
kubectl wait node/ferry-gang-worker --for=jsonpath='{.status.allocatable.example\.com/gpu}'=3 --timeout=60s
```

`kind` switches your `kubectl` to the new cluster. The last two commands write a pretend device count into the node,
which is all that a device plugin would report, and waits until the kubelet has picked it up.

![Two ways to schedule with three devices, a training run of four workers and a small job. Pod by Pod, three workers take all devices and wait for the fourth, so nothing finishes. As a gang, no worker starts, the devices stay free and the small job runs.](images/gang.png)

### Pod by Pod

```bash
kubectl apply -f lessons/23-ai-workloads/manifests/training.yaml
sleep 5
kubectl apply -f lessons/23-ai-workloads/manifests/report.yaml      # needs one device for 3 seconds
sleep 5
kubectl get pods
```

```text
NAME               READY   STATUS    RESTARTS   AGE
forecast-0-f5vnc   1/1     Running   0          13s
forecast-1-tmbsk   1/1     Running   0          13s
forecast-2-prd7z   1/1     Running   0          13s
forecast-3-77788   0/1     Pending   0          13s
report-btp2h       0/1     Pending   0          8s
```

`kubectl logs -l app=forecast --tail=1` shows what the three running workers do:

```text
waiting for worker 3
waiting for worker 3
waiting for worker 3
```

They hold all three devices and wait for a fourth that cannot come. The report needs one device for three
seconds and does not get it. All devices are allocated, and nothing will ever finish.

### As a gang

[manifests/training-gang.yaml](manifests/training-gang.yaml) differs in three lines:

```yaml
spec:
  parallelism: 4
  scheduling:
    schedulingPolicy:
      gang: {}
```

```bash
kubectl delete -f lessons/23-ai-workloads/manifests/training.yaml -f lessons/23-ai-workloads/manifests/report.yaml
kubectl apply -f lessons/23-ai-workloads/manifests/training-gang.yaml
kubectl apply -f lessons/23-ai-workloads/manifests/report.yaml
kubectl wait --for=condition=Complete job/report --timeout=60s
kubectl get pods,podgroups
```

```text
NAME                   READY   STATUS      RESTARTS   AGE
pod/forecast-0-5gk77   0/1     Pending     0          12s
pod/forecast-1-lvtk6   0/1     Pending     0          12s
pod/forecast-2-mzhkc   0/1     Pending     0          12s
pod/forecast-3-qwzff   0/1     Pending     0          12s
pod/report-knh85       0/1     Completed   0          12s

NAME                                                                      POLICY   WORKLOAD             STATUS          AGE
podgroup.scheduling.k8s.io/forecast-64cd4fc55-forecast-pgt-0-5db4b8896f   Gang     forecast-64cd4fc55   Unschedulable   12s
podgroup.scheduling.k8s.io/report-85cdd95b69-report-pgt-0-67545d58f8      Basic    report-85cdd95b69    Scheduled       12s
```

The Job controller made a **PodGroup** for the four Pods. (An ordinary Job gets one too, with the policy `Basic`,
which means Pod by Pod.) The scheduler looks at the group as one thing, finds three places for four Pods, and places
none. The devices stay free and the report is written. The group explains itself in its conditions
(`kubectl describe podgroups`):

```text
scheduling policy's minimum threshold (4) cannot be satisfied: 3 scheduled, 1 unschedulable, ...
```

Now offer a fourth device:

```bash
kubectl patch node ferry-gang-worker --subresource=status --type=merge \
  -p '{"status": {"capacity": {"example.com/gpu": "4"}}}'
kubectl wait --for=condition=Complete job/forecast --timeout=120s
```

In our run all four workers were running 17 seconds after the node offered the fourth
device, and the run completed. The delay is the scheduler retrying a group that failed before.

### How often does this happen?

A run that is larger than the cluster is an obvious mistake. The dangerous case is two runs that would both
fit, one after the other. [gang-trials.sh](gang-trials.sh) starts two runs of four workers at the same moment on
a node with six devices, and gives them 75 seconds. (To repeat it, set the count to 6 with the patch command above.)

| | Both runs finished | Not finished after 75 s |
|---|---|---|
| Pod by Pod | 15 of 20 | 5 of 20 |
| As gangs | 20 of 20 | 0 of 20 |

In four of the five failures each run held three devices. In the fifth the split was four and two, which cannot
deadlock. It was probably just too slow for our limit, on a busy machine.

Without gangs, the outcome depends on the order in which the scheduler happens to see eight Pods. If one run
gets four devices, it finishes and the other follows. If they get three each, both hold what the other needs,
for ever. That is a deadlock, and it appears "sometimes", which makes it so unpleasant to find.

## The field that disappears

Apply the gang version to the ordinary course cluster, where the switches are off:

```bash
kubectl config use-context kind-ferry
kubectl apply -f lessons/23-ai-workloads/manifests/training-gang.yaml
kubectl get job forecast -o jsonpath='{.spec.scheduling}'
```

```text
service/forecast created
job.batch/forecast created
```

The last command prints nothing. The field is gone. There was no error and no warning, and
`kubectl explain job.spec.scheduling` even describes it on this cluster. The API server knows the field, sees that
its feature is off, and drops it. The Job then runs Pod by Pod, exactly what you wanted to avoid.

This is how Kubernetes treats fields of disabled features in general. So after using a beta or alpha field,
**read the object back** and check that the field is there.

## What is ready, and what is not

As of v1.38:

| Feature | Status | On by default |
|---|---|---|
| Device plugins | Stable (v1.26) | Yes |
| DRA, `resource.k8s.io/v1` | Stable (v1.34) | Yes |
| DRA: list of alternatives ("this device, or else two of those") | Stable (v1.36) | Yes |
| DRA: devices requested through a classic resource name | Stable (v1.37) | Yes |
| DRA: partitionable devices, consumable capacity, binding conditions | Stable (v1.38) | Yes |
| DRA: preemption | Alpha (v1.38) | No |
| Gang scheduling, `PodGroup`, `Workload` (gate `GenericWorkload`) | Beta (v1.37) | No |
| `spec.scheduling` on a Job (gate `WorkloadWithJob`) | Beta (v1.38) | No |
| Topology-aware workload scheduling, `CompositePodGroup` | Beta (v1.38) | No |
| `spec.scheduling` on a Deployment (gate `WorkloadWithDeployment`) | Alpha (v1.38) | No |
| Adding containers to a running Pod (gate `DynamicContainers`) | Alpha (v1.38) | No |

"Stable" describes the Kubernetes API. Your device also needs a driver that supports the feature. Check the
notes of your vendor's DRA driver, not only this table.

## Who goes first: queues and Kueue

Gang scheduling answers "can this run start now?". It does not answer "whose turn is it?". With three teams and
one pool of devices, whoever submits first takes everything.

[Kueue](https://kueue.sigs.k8s.io/) is a separate project of the Kubernetes community that adds queues. Jobs are
created in a paused state. Kueue compares them with the quota of their team, and releases a job when there is
room. A team may borrow what others leave unused, and give it back when they need it. The ordinary scheduler
then places the Pods, so the two work side by side:

| Question | Answered by |
|---|---|
| May this team use more devices now? | Kueue |
| Do all workers of this run fit at once? | Gang scheduling |
| Which node, and which device? | The scheduler and DRA |

Kueue does not need the beta features above. It has its own, time-based way of all-or-nothing: if the Pods of a
job are not ready in time, it takes the job back. Where you cannot change feature gates, as is usual
with managed services, that is the practical choice today. We did not install Kueue for this lesson.

## Serving a model

A model server is a Deployment with unusual numbers. Four habits from earlier lessons need another look.

**Rolling updates.** With the defaults, a Deployment with two replicas starts a new Pod before it stops an old
one. If both devices are in use, where should the new Pod go? We tried it:

```text
error: timed out waiting for the condition

NAME                     READY   STATUS    RESTARTS   AGE
model-587dd9b649-qk8qp   0/1     Pending   0          20s
model-654875f845-cczx8   1/1     Running   0          22s
model-654875f845-dlxrp   1/1     Running   0          22s
```

The update waits for ever for a third device. Either keep one spare, or accept one server less during the
update with `maxSurge: 0` and `maxUnavailable: 1`. With that setting the same update finished.

**Starting up.** Loading a model takes minutes. Give it a startup probe with enough patience (lesson 07), or the
liveness probe will restart it halfway, again and again.

**Where the model lives.** In the application image, every small code change ships gigabytes. On a shared
volume, or in an image of its own mounted as an image volume (stable since v1.36), code and model change
separately.

**Scaling.** CPU usage says little about a model server. Scale on what users feel: requests waiting, or the
time to the first word. And because a new copy takes minutes, keep a minimum that carries normal load.

For traffic, the [Gateway API Inference Extension](https://gateway-api-inference-extension.sigs.k8s.io/) teaches
gateways such as the one in lesson 11 to send a request to the model server with the shortest queue. For models
so large that one copy spans several nodes, a copy is itself a gang.

## Agents: Pods that change while they run

An AI agent often needs a fresh, isolated place to run a piece of generated code, for a few seconds. Creating a
Pod each time means scheduling, network and volumes each time.

Kubernetes v1.38 has an **alpha** answer, called Dynamic Pods: containers can be added to a Pod that already
runs, and removed from it, through a new endpoint, `pods/dynamic`. We switched on the `DynamicContainers` gate in
a throwaway cluster and added a container with this command (shortened):

```text
kubectl patch pod agent --subresource=dynamic -p '{"spec": {"containers": [{"name": "task-1", ...}]}}'
```

```text
["main",  0,{"running":{"startedAt":"2026-12-29T12:31:28Z"}}]
["task-1",0,{"running":{"startedAt":"2026-12-29T12:31:30Z"}}]
```

The second container runs, and `main` was not restarted (the zero is its restart count). On a cluster with
default settings the same command answers `the server could not find the requested resource`.

Treat this as something to watch, not to use. Two points are worth knowing already. Whoever may write to
`pods/dynamic` can run any code in that Pod, and the standard `edit` and `admin` roles do not include it. And an
admission policy that covers only `pods` does not see these changes, which is why the policy in lesson 22
lists `pods/dynamic`. Containers in one Pod also share its network and its service account, so this does not
isolate untrusted code from the agent.

## Design guidance

- **Ask first whether you need a device at all.** Small models and many forecasts run well on CPU, and
  everything in lessons 04 to 13 applies unchanged. A hosted model behind an API is another honest answer.
- **Use what your vendor supports.** If you have one kind of GPU and whole-device Pods, a device plugin is
  fine. Choose DRA when you need to select by property, to share, or to split.
- **Describe needs, not products.** "At least 40Gi" survives the next hardware generation. A model name does
  not.
- **Keep other Pods away** from expensive nodes with a taint (lesson 12).
- **Never start a multi-worker run without all-or-nothing,** through gang scheduling or Kueue.
- **Save progress.** A long training run will be interrupted. Write checkpoints to storage, and let a restarted
  Job continue from the last one.
- **Watch use, not allocation.** Our deadlocked devices were 100% allocated and did nothing. Measure what the
  device really does, with the exporter of your vendor.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `cannot allocate all claims`, although capacity is free | Fragmentation, or a selector nothing matches | Compare the claim with `kubectl get resourceslices -o yaml` |
| Sharing works for one Pod per device only | The claim does not name every capacity, so it takes the default of the others | Request each capacity (see the exercise) |
| A training Job hangs with some Pods `Running` | It started without all workers | Gang scheduling or Kueue |
| `spec.scheduling` has no effect | The feature gates are off and the field was dropped | Read the object back; enable the gates or use Kueue |
| An update of a model server never finishes | The extra Pod finds no device | `maxSurge: 0`, `maxUnavailable: 1` |
| The model server restarts while it loads | The liveness probe is less patient than the loading time | Add a startup probe |
| `field is immutable` when changing a claim template | Its spec cannot be edited | Delete it and create it again, or use a new name |

## Break it, then fix it

Back on the course cluster, install the driver so that its two devices of 80Gi can be shared, and start four
small models that need 30Gi each. Two fit on each device, 60Gi of 80Gi, so all four should run:

```bash
kubectl delete -f lessons/23-ai-workloads/manifests/training-gang.yaml
kubectl delete deployment,pod --all
kubectl wait --for=delete pod --all --timeout=60s
helm upgrade --install dra-example-driver \
  oci://registry.k8s.io/dra-example-driver/charts/dra-example-driver --version 0.5.0 \
  --namespace dra-example-driver --create-namespace --reset-values \
  --set kubeletPlugin.numDevices=1 --set gpuAllowMultipleAllocations=true --wait
bash lessons/23-ai-workloads/wait-for-devices.sh 2      # one on each worker
kubectl apply -f lessons/23-ai-workloads/manifests/broken.yaml
sleep 8
kubectl get pods
```

```text
NAME                      READY   STATUS    RESTARTS   AGE
shared-74f4867dc9-hnd2w   0/1     Pending   0          8s
shared-74f4867dc9-mqf4c   1/1     Running   0          8s
shared-74f4867dc9-vcrkc   0/1     Pending   0          8s
shared-74f4867dc9-ztp2n   1/1     Running   0          8s
```

Only two run. Find out what the running ones really took.

<details>
<summary>Hint</summary>

Look at `status.allocation.devices.results` of a granted claim, at `consumedCapacity`. Then look at the
`requestPolicy` of each capacity in the ResourceSlice.

</details>

<details>
<summary>Solution</summary>

```json
{"compute": "100", "memory": "30Gi"}
```

The claim asks for memory only. The device also has a capacity called `compute`, and the driver declares a
default for claims that do not mention it: `"default": "100"`, all of it. So each Pod takes the whole device
without having asked for it.

Name both capacities, as in [manifests/shared-gpu.yaml](manifests/shared-gpu.yaml). The spec of a claim template
cannot be changed, so delete first:

```bash
kubectl delete -f lessons/23-ai-workloads/manifests/broken.yaml
kubectl apply -f lessons/23-ai-workloads/manifests/shared-gpu.yaml
kubectl rollout status deployment/shared --timeout=60s
```

All four Pods run. We walked into this one ourselves while writing the lesson.

</details>

## The story so far

The company can train a forecast and serve a small model without wasting its rare devices, and you know which
parts to wait for. All of this ran on a cluster that you operate yourself, in containers on one machine.
Lesson 24 moves to a cluster that somebody else operates.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Device plugin | Simple, supported everywhere | Only a count: no selection |
| DRA, whole devices | Choose by property, one claim per Pod | A newer driver, more objects to read |
| Partitions | Strict parts, if the hardware enforces them | Fragmentation |
| Consumable capacity | Flexible shares | Isolation depends on the driver |
| Gang scheduling | No half-started runs | Beta, needs feature gates; a large run may wait long |
| Kueue | Fair queues and quotas | One more component to run |

## Check yourself

**1. What can a ResourceClaim express that `nvidia.com/gpu: 1` cannot?**

<details>
<summary>Answer</summary>

Properties and amounts: at least 40Gi of memory, a certain model, a part of a device, or a list of
alternatives. The classic request is only a whole number.

</details>

**2. Two devices are each a quarter used. Why might a Pod that needs a whole device still wait?**

<details>
<summary>Answer</summary>

One and a half devices are free, but no single one is. The quarters sit on different devices. Pack small
workloads together to keep whole devices free.

</details>

**3. Two training runs of four workers share six devices. Why does this sometimes work and sometimes hang?**

<details>
<summary>Answer</summary>

The scheduler places Pod by Pod. If one run gets four devices, it finishes and the other follows. If each gets
three, both wait for a device that the other holds. Gang scheduling removes the second case.

</details>

**4. You add `spec.scheduling` to a Job, `kubectl apply` reports `created`, and the Job still starts half. What do
you check first?**

<details>
<summary>Answer</summary>

Read the Job back. If the field is missing, the cluster does not have the feature gates enabled and dropped it
without a message.

</details>

**5. A model server with three replicas uses all three devices. What happens on `kubectl set image`, with the
default strategy?**

<details>
<summary>Answer</summary>

The defaults allow one Pod more and none less (25% of three, rounded up and down). The extra Pod finds no
device, so the update stands still, while the old Pods go on serving. Use `maxSurge: 0` and
`maxUnavailable: 1`, or keep a spare device.

</details>

**6. Your platform team says "all GPUs are allocated, we need more". What would you ask?**

<details>
<summary>Answer</summary>

Whether they are *used*. Half-started training runs, idle notebooks and fragmentation all look like full
allocation. Compare with a measurement from the device itself.

</details>

## Key points

- AI workloads are hard because devices are rare, differ from each other, and are often needed in groups.
- DRA describes devices and matches claims to them. It is stable, and so are splitting and sharing.
- Half a training run is worse than none. Gang scheduling prevents it. It is beta and off by default.
- Fields of disabled features vanish without a message. Read objects back.
- A default update of a model server needs a spare device.
- Allocated is not the same as used.

## Clean up

```bash
kind delete cluster --name ferry-gang
kubectl config use-context kind-ferry
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-23
helm uninstall dra-example-driver --namespace dra-example-driver
kubectl delete namespace dra-example-driver
```

To check everything in this lesson automatically: `bash lessons/23-ai-workloads/verify.sh`

## Read more

- [Dynamic Resource Allocation](https://kubernetes.io/docs/concepts/resource-management/dynamic-resource-allocation/)
- [Device capacity sharing and partitioning](https://kubernetes.io/docs/concepts/resource-management/dynamic-resource-allocation/capacity-sharing/)
- [Gang scheduling](https://kubernetes.io/docs/concepts/scheduling-eviction/gang-scheduling/)
- [PodGroup API](https://kubernetes.io/docs/concepts/workloads/podgroup-api/)
- [Dynamic containers](https://kubernetes.io/docs/concepts/workloads/pods/dynamic-containers/)
- [Kueue](https://kueue.sigs.k8s.io/docs/overview/)
