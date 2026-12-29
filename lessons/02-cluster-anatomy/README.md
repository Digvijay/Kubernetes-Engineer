# 02. Cluster anatomy: who does what

[Previous: Why Kubernetes](../01-why-kubernetes/README.md) | [Course home](../../README.md) | [Next: Pods](../03-pods/README.md)

**Time:** 75 minutes | **Runs on:** the course cluster | **You need:** lesson 01

**After this lesson you can** name the parts of a cluster and their jobs, follow a file from
`kubectl apply` to a running program, predict what breaks when one part stops, look up any setting without
leaving the terminal, and work on the same object as someone else without undoing their changes.

## In plain words

Imagine a large car repair garage with many bays and one front office.

In the office hangs a job board, and only the receptionist may write on it. You ask for a new set of
brakes. She checks your request and puts a card on the board. That is all she does. She never touches a
spanner.

A planner watches the board. When he sees a card without a bay number, he picks a bay and asks her to
write it down. Foremen watch it too. Each compares what customers ordered with the cards that exist, and
asks for the missing ones. In every bay stands a mechanic, who looks for cards with the number of her own
bay, and does the work.

Nobody shouts orders across the hall. Each person reads the board, does one small job and reports back.
And if the office closes for an afternoon, the mechanics carry on with the cars they have. If an engine
stalls, they start it again. Only new orders have to wait.

A Kubernetes cluster works like that, down to the closed office. In this lesson we close it on purpose.

## Words you will meet

| Word | Meaning |
|---|---|
| Control plane | The parts that store what you asked for and decide what to do |
| API server | The front door: every request, from people and from parts, goes through it |
| etcd | The database that holds every object in the cluster |
| Scheduler | The part that chooses a node for each new Pod |
| Controller | A loop that compares what is wanted with what exists, and corrects one kind of thing |
| Controller manager | One program that contains the built-in controllers |
| kubelet | The agent on each node that starts and watches containers |
| Container runtime | The program that actually runs containers; here containerd |
| Object | One entry in the cluster's records, such as a Deployment or a Pod |
| Namespace | A named area that groups objects and keeps their names apart |

## The problem

In lesson 01 you handed in a file and two Pods appeared. It felt like magic, and magic is hard to repair.

Suppose that one day you apply a file, `kubectl` says `created`, and nothing happens. No error, no Pod.
Where do you look? The answer depends on which part had the next move. Once you know the parts and the
order in which they act, "nothing happens" turns into a short list of suspects.

It also answers a question people ask when they first run something important: if the control plane goes
down, do my users notice?

## How it works

### The parts

![kubectl, the scheduler, the controller manager and the worker nodes all connect to the API server. Only the API server reads and writes etcd. Each worker node runs a kubelet, containerd and kube-proxy.](images/cluster-anatomy.png)

**The control plane** decides and remembers:

- The **API server** (`kube-apiserver`) receives every request, checks who you are and whether the request
  is valid, and stores the result.
- **etcd** is the database behind it. Only the API server talks to it. If you lose etcd and have no
  backup, you lose the cluster's memory.
- The **scheduler** (`kube-scheduler`) looks for Pods without a node and picks one for each.
- The **controller manager** (`kube-controller-manager`) runs dozens of small loops, one for each kind of
  work: Deployments, ReplicaSets, nodes that stop responding, and so on.

**Every node** does the work:

- The **kubelet** watches for Pods assigned to its node, starts them and reports how they are.
- The **container runtime** does the actual starting. The kubelet asks, and containerd acts.
- **kube-proxy** writes the network rules that make Services work (lesson 05).

A cluster at a cloud provider has one more part, the cloud controller manager, which creates things like
load balancers there. Ours has none.

You can see most of them as Pods in the namespace `kube-system`:

```bash
kubectl get pods --namespace kube-system -o wide
```

```text
NAME                                          READY   STATUS    NODE
coredns-5bd47d7fd4-dhz9f                      1/1     Running   ferry-control-plane
coredns-5bd47d7fd4-gd468                      1/1     Running   ferry-control-plane
etcd-ferry-control-plane                      1/1     Running   ferry-control-plane
kindnet-9kd9x                                 1/1     Running   ferry-worker
kube-apiserver-ferry-control-plane            1/1     Running   ferry-control-plane
kube-controller-manager-ferry-control-plane   1/1     Running   ferry-control-plane
kube-proxy-f495n                              1/1     Running   ferry-worker
kube-scheduler-ferry-control-plane            1/1     Running   ferry-control-plane
```

(Shortened: `kindnet` and `kube-proxy` run on every node.) CoreDNS answers name lookups inside the
cluster. Its two Pods can land on any node, so yours may sit elsewhere. Remember where they are, because it
matters later. And kindnet connects the Pods' networks. The kubelet is missing from the list. It cannot be a
Pod, because it is what starts Pods. It runs as an ordinary program on each node.

That raises a riddle: who starts the API server, if Pods come from the API server? The kubelet on the
control-plane node does, from files on its own disk:

```bash
docker exec ferry-control-plane ls /etc/kubernetes/manifests
```

```text
etcd.yaml
kube-apiserver.yaml
kube-controller-manager.yaml
kube-scheduler.yaml
```

Pods that a kubelet starts from local files are called **static Pods**. We use this folder in a moment to
switch parts off.

### They cooperate by watching

Look at the arrows in the picture again. The scheduler does not call a kubelet. The controllers do not
call the scheduler. Each part keeps a connection open to the API server and says: *tell me when something
of this kind changes*. That is a **watch**.

This design explains a lot of Kubernetes. A part can be restarted, and it simply reads the current state
and carries on. A new part can be added without telling the others, which is how extensions work (lesson
22). And if a part is missing, its step does not happen, while everything before it still does.

## What happens when you apply a file

```bash
kubectl create namespace lesson-02
kubectl config set-context --current --namespace lesson-02
kubectl apply -f lessons/02-cluster-anatomy/manifests/booking.yaml
kubectl rollout status deployment/booking
```

We watched Deployments, ReplicaSets, Pods and events at the same time while applying the Deployment in
[manifests/booking.yaml](manifests/booking.yaml), and put the changes in order. The clock starts when the
Deployment was stored:

![Step 1: the API server stores the Deployment. Step 2: the deployment controller creates a ReplicaSet after 15 ms. Step 3: the ReplicaSet controller creates the first Pod after 62 ms. Step 4: the scheduler assigns a node after 84 ms. Step 5: the kubelet starts the container, running after 3.8 seconds. Step 6: the status is updated.](images/apply-trace.png)

Here is the trace itself, with some lines left out:

```text
+0.000  Deployment  booking                     stored
+0.015  ReplicaSet  booking-6dffb6dc78          wants 2, has 0
+0.062  Pod         booking-6dffb6dc78-jtmq8    node <none>          Pending
+0.084  Pod         booking-6dffb6dc78-jtmq8    node ferry-worker2   Pending
+1.252  Event       kubelet: Container image "ferry/booking:v1" already present on machine
+3.067  Event       kubelet: Container started
+3.758  Pod         booking-6dffb6dc78-jtmq8    10.244.2.4           Running
+3.854  Deployment  booking                     1 ready
```

1. **`kubectl` sends the file.** With `kubectl apply -f FILE -v=6` you see the requests. It asked whether
   the Deployment exists (`404 Not Found`) and then created it (`201 Created`). At that point `kubectl`
   prints `created` and is finished. Nothing is running yet. **`created` means "written down", not "it
   works".**
2. **The deployment controller** sees a Deployment without a ReplicaSet, and creates one.
3. **The ReplicaSet controller** sees that two Pods are missing, and creates them. They are only entries
   in the records. The node field is empty.
4. **The scheduler** sees a Pod without a node, compares the nodes, and writes a name on it.
5. **The kubelet** on that node sees a Pod with its name on it. It prepares the network, makes sure that
   the image is there, and asks containerd to start the container.
6. **Status flows back.** The kubelet reports that the Pod runs, the ReplicaSet counts it, the Deployment
   counts that.

Deciding took less than a tenth of a second. Starting took almost four. If a rollout feels slow, the time
nearly always goes into the last part: pulling images and waiting for the program.

You can read most of this story afterwards. Each part leaves **events**, with its name on them:

```bash
kubectl get events --sort-by=.metadata.creationTimestamp -o custom-columns=FROM:.reportingComponent,REASON:.reason,MESSAGE:.message
```

```text
FROM                    REASON              MESSAGE
deployment-controller   ScalingReplicaSet   Scaled up replica set booking-6dffb6dc78 from 0 to 2
default-scheduler       Scheduled           Successfully assigned lesson-02/booking-6dffb6dc78-2xttj to ferry-worker
default-scheduler       Scheduled           Successfully assigned lesson-02/booking-6dffb6dc78-2cd22 to ferry-worker2
replicaset-controller   SuccessfulCreate    Created pod: booking-6dffb6dc78-2cd22
replicaset-controller   SuccessfulCreate    Created pod: booking-6dffb6dc78-2xttj
kubelet                 Created             Container created
kubelet                 Pulled              Container image "ferry/booking:v1" already present on machine and ...
kubelet                 Started             Container started
```

(The second Pod's `kubelet` lines are left out.) Most of this happened within one second, and events are
only sorted to the second, so do not trust the order of neighbours. Look at **who** appears in the `FROM`
column. No `default-scheduler`? The Pod was never given a node. No `kubelet`? No node has started on it. Events are kept for one
hour by default, so look at them soon.

## Take one part away

The best way to learn what a part does is to do without it. Do this only on a practice cluster. Moving a
file out of the static Pod folder stops that part. The kubelet needs a moment to notice, so wait until it
is gone, and then ask for a third copy:

```bash
docker exec ferry-control-plane mv /etc/kubernetes/manifests/kube-scheduler.yaml /etc/kubernetes/
kubectl wait --for=delete pod/kube-scheduler-ferry-control-plane --namespace kube-system --timeout=60s
kubectl scale deployment/booking --replicas=3
sleep 10
kubectl get pods -o wide
```

**Without the scheduler**, the third copy goes nowhere:

```text
NAME                       READY   STATUS    RESTARTS   AGE   IP            NODE
booking-6dffb6dc78-47hst   0/1     Pending   0          12s   <none>        <none>
booking-6dffb6dc78-jtmq8   1/1     Running   0          25s   10.244.2.4    ferry-worker2
booking-6dffb6dc78-vpg7w   1/1     Running   0          25s   10.244.1.10   ferry-worker
```

`kubectl describe pod` ends with `Events: <none>`. There is no error, because the part that would have
complained is the one that is missing. We moved the file back, and two seconds later the Pod was ready:

```bash
docker exec ferry-control-plane mv /etc/kubernetes/kube-scheduler.yaml /etc/kubernetes/manifests/
kubectl rollout status deployment/booking
```

**Without the controller manager** it gets stranger. Switch it off in the same way, create a second
Deployment, and delete all three Pods of the first:

```bash
docker exec ferry-control-plane mv /etc/kubernetes/manifests/kube-controller-manager.yaml /etc/kubernetes/
kubectl wait --for=delete pod/kube-controller-manager-ferry-control-plane --namespace kube-system --timeout=60s
kubectl create deployment second --image=ferry/booking:v1 --replicas=2
kubectl delete pods -l app=booking
kubectl get deployment,replicaset,pod
```

```text
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/booking   3/3     3            3           36s
deployment.apps/second    0/2     0            0           8s

NAME                                 DESIRED   CURRENT   READY   AGE
replicaset.apps/booking-6dffb6dc78   3         3         3       36s
```

`second` has no ReplicaSet, which makes sense: nobody was there to create one. Now read the first line
again. **`booking` says `3/3` ready, and there is not a single Pod.** The list of Pods is empty.

The status of an object is not measured when you ask. It is a note that a controller wrote the last time
it looked. If the controller stops, the note stays and slowly becomes untrue. Put the file back:

```bash
docker exec ferry-control-plane mv /etc/kubernetes/kube-controller-manager.yaml /etc/kubernetes/manifests/
kubectl wait --for=condition=Available deployment/second --timeout=120s
kubectl get deployment,replicaset,pod
```

The controllers needed 23 seconds to return, and then everything was corrected within moments.

So when what you see contradicts itself, ask who wrote it, and whether that part is still running.

## Close the office

What do users notice when the whole control plane is gone? We froze the control-plane node for 60 seconds.
In kind a node is a container, so one command is enough:

```bash
docker pause ferry-control-plane
kubectl get pods --request-timeout=5s
```

`kubectl` stopped working at once: `Unable to connect to the server`. There is no API server to ask any
more. Now kill every booking program on one worker node by force, and look on that node six seconds later:

```bash
docker exec ferry-worker pkill -9 booking
sleep 6
docker exec ferry-worker crictl ps --all --name booking
```

```text
CONTAINER       CREATED          STATE     NAME      ATTEMPT   POD
c45a3c2a433c8   5 seconds ago    Running   booking   1         booking-6dffb6dc78-tmddv
4fbf9ec61c0da   12 seconds ago   Exited    booking   0         booking-6dffb6dc78-tmddv
```

These are the lines for one Pod. The others on that node look the same. The kubelet had restarted it on its
own. It knows which Pods belong on its node and does not need
permission to repair them. The mechanic does not wait for the office to restart a stalled engine.

During the same minute two clients inside the cluster called the booking service without a pause. One used
its name, the other its address. We expected both to be fine:

| Client calls | Answered | Failed |
|---|---|---|
| `http://10.96.x.x/` (the Service address) | 478 | 0 |
| `http://booking/` (the Service name) | 54 | 47 |

Every failure said `Resolving timed out`. The booking service was healthy the whole time. The **name
lookup** was not. CoreDNS runs as two Pods, and one of them happened to be on the control-plane node. It
froze with it, and about half of the questions went to the half that was frozen.

We repeated the experiment twice, with the DNS Pods in other places:

| CoreDNS Pods on the control-plane node | By address: answered, failed | By name: answered, failed |
|---|---|---|
| None | 481, 0 | 462, 0 |
| One of two | 478, 0 | 54, 47 |
| Both | 474, 0 | 7, 53 |

When you have seen enough, open the office again:

```bash
docker unpause ferry-control-plane
sleep 15
kubectl get nodes
```

The API server answered within a second. After a longer pause the node may show `NotReady` for a few
seconds before it recovers.

So the textbook answer, "your applications keep running without the control plane", is right, with one
condition: **as long as nothing they depend on lives on the control-plane machines.** It is worth checking
in your own cluster, before the day you need to know:

```bash
kubectl get pods --all-namespaces -o wide --field-selector spec.nodeName=ferry-control-plane
```

| Without the control plane | Works? | Why |
|---|---|---|
| Running programs | Yes | The kubelet and the runtime are on the node |
| Traffic between Pods and to Services | Yes | The rules are already on each node |
| Restarting a crashed container | Yes | The kubelet does that alone |
| Replacing a lost Pod | No | Needs controllers and the scheduler |
| Taking Pods that are not ready out of a Service | No | Nobody updates the list |
| `kubectl`, deployments, scaling | No | They all need the API server |

An outage of the control plane is not an emergency for your users in the first minutes. It becomes one with
time, because nothing that breaks beyond a single container is replaced. That is why production clusters
run several copies of the control plane.

## Finding your way around the API

Everything in Kubernetes is an **object** of some kind, and the cluster can tell you which kinds it knows:

```bash
kubectl api-resources --api-group=apps
```

```text
NAME                  SHORTNAMES   APIVERSION   NAMESPACED   KIND
controllerrevisions                apps/v1      true         ControllerRevision
daemonsets            ds           apps/v1      true         DaemonSet
deployments           deploy       apps/v1      true         Deployment
replicasets           rs           apps/v1      true         ReplicaSet
statefulsets          sts          apps/v1      true         StatefulSet
```

Our cluster knows 71 kinds. The `APIVERSION` and `KIND` columns are exactly what goes into the first two
lines of a manifest, and the short names save typing: `kubectl get deploy`.

To learn what may go **inside** one, ask `kubectl explain`. It is always right for the cluster you are
connected to, which cannot be said of search results:

```bash
kubectl explain pod.spec.restartPolicy
```

```text
KIND:       Pod
VERSION:    v1

FIELD: restartPolicy <string>
ENUM:
    Always
    Never
    OnFailure

DESCRIPTION:
    restartPolicy is the restart policy for all containers within the pod. One
    of Always, OnFailure, Never. In some contexts, only a subset of those values
    may be permitted. Default to Always.
```

You go deeper by adding the next field after a dot. `kubectl explain deployment.spec --recursive` prints
the whole tree.

### Namespaces

A **namespace** groups objects. Two teams can each have a Deployment called `booking`, as long as they are
in different namespaces. Deleting a namespace deletes everything in it, which is why each lesson uses its
own.

The `NAMESPACED` column shows that not everything lives in one. Nodes, persistent volumes and namespaces
themselves belong to the whole cluster. `kubectl api-resources --namespaced=false` lists them.

A namespace is a folder with rules attached, not a wall. By default a Pod in one namespace can open
connections to a Pod in any other. You add the walls yourself: permissions (lesson 14), network policies
(lesson 16) and limits on resources (lesson 08).

## Applying as one of several

You already know that `kubectl apply` can be repeated safely. But what if somebody else changes the same
object? Our file asks for two copies. A colleague runs `kubectl scale`, because it is busy. Then we apply
our file again:

```bash
kubectl scale deployment/booking --replicas=5
kubectl apply -f lessons/02-cluster-anatomy/manifests/booking.yaml
kubectl get deployment booking -o jsonpath='{.spec.replicas}{"\n"}'
```

```text
deployment.apps/booking scaled
deployment.apps/booking configured
service/booking unchanged
2
```

Back to two, without a word. The colleague's change was wiped out, and neither of us was told.

**Server-side apply** handles this better. The API server itself merges the file and records who set each
field. It has been stable since 1.22, and you turn it on with one flag. The same story again:

```bash
kubectl apply --server-side -f lessons/02-cluster-anatomy/manifests/booking.yaml
kubectl scale deployment/booking --replicas=5
kubectl apply --server-side -f lessons/02-cluster-anatomy/manifests/booking.yaml
```

The first apply takes over the object. The second one is refused:

```text
error: Apply failed with 1 conflict: conflict with "kubectl" with subresource "scale" using apps/v1: .spec.replicas
Please review the fields above--they currently have other managers. Here
are the ways you can resolve this warning:
* If you intend to manage all of these fields, please re-run the apply
  command with the `--force-conflicts` flag.
* If you do not intend to manage all of the fields, please edit your
  manifest to remove references to the fields that should keep their
  current managers.
```

Nothing was changed, and the message names the exact field. You now have a real choice. Is your file in
charge of the count? Then add `--force-conflicts`. Should someone else decide it, such as an autoscaler?
Then **remove** `replicas` from your file. Here `grep -v` leaves that line out:

```bash
grep -v 'replicas:' lessons/02-cluster-anatomy/manifests/booking.yaml | kubectl apply --server-side -f -
kubectl get deployment booking -o jsonpath='{.spec.replicas}{"\n"}'
```

The apply succeeds and the count stays at five. That is how a file and an autoscaler share one Deployment
(lesson 13).

To see who owns what, look at the managers of an object:

```bash
kubectl get deployment booking --show-managed-fields -o yaml
```

Before you change anything important, `kubectl diff -f FILE` shows what would be different, without doing
it.

## Design guidance

- **Run more than one control-plane node in production**, or let a provider run it (lesson 24). Three is
  the usual number, because etcd needs a majority to agree.
- **Back up etcd** if you run your own control plane. It is the only part with a memory.
- **Keep applications off the control-plane nodes**, and check where cluster DNS runs. Spread its copies
  over different machines.
- **Let scripts wait for a result.** `created` only means stored. Use `kubectl rollout status` or
  `kubectl wait`.
- **One owner per field.** If a file, a colleague and an autoscaler all set the count, they will fight.
  Prefer server-side apply when several tools touch the same object.
- **Use a namespace per app or per team**, not one for everything, and not `default`.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `created`, but no Pods | A controller is not running, or refuses to create them | Read the events of the Deployment and the ReplicaSet |
| Pod `Pending`, with a `FailedScheduling` event | The scheduler found no suitable node | Read the event; it says why (lesson 12) |
| Pod `Pending`, with no events at all | No scheduler has looked at it | Check `schedulerName`, and that the scheduler runs |
| `READY 3/3`, but nothing answers | The status is old, because the controllers are down | Look at the Pods themselves and at `kube-system` |
| `Unable to connect to the server` | The API server is not reachable | Your apps probably still run. Check them directly before you restart anything |
| `Apply failed with 1 conflict` | Someone else manages that field | Decide who owns it: force it, or remove it from your file |
| `NotFound`, although it exists | The wrong namespace | Add `--namespace`, or search with `--all-namespaces` |

## Break it, then fix it

Apply the exercise file and wait a moment:

```bash
kubectl apply -f lessons/02-cluster-anatomy/manifests/broken.yaml
kubectl get deployment,replicaset,pod
```

The Deployment was created, and so were the ReplicaSet and two Pods. None of them starts. Use the trace
above to work out which step did not happen. Then find the line in
[manifests/broken.yaml](manifests/broken.yaml) that causes it.

<details>
<summary>Hint</summary>

The Pods exist, so steps 1 to 3 went well. Which field does step 4 fill in? Check it with
`kubectl get pods -o wide`, and then look at the events of one Pod. What you do not find there is the clue.

</details>

<details>
<summary>Solution</summary>

The Pods are `Pending`, `NODE` is `<none>`, and there are no events. If the scheduler had tried and failed,
it would have left a `FailedScheduling` event. Silence means that nobody tried.

The file says `schedulerName: ferry-scheduler`. A cluster can have several schedulers, and each only takes
the Pods that ask for it by name. Ours has one, called `default-scheduler`, so it ignores these Pods, and
the scheduler they are waiting for does not exist. Delete the line and apply again. The Deployment replaces
the Pods, and they start.

Notice how the reasoning went: last step that happened, next step in the chain, the part responsible. You
can use it for almost everything that gets stuck.

</details>

## The story so far

You know who made your two booking Pods appear, and in which order. You have seen the service carry on
without its control plane, and you know the hidden condition. Still missing: we have treated the Pod as a
box that is either running or not. Lesson 03 opens it, because that is where your own program lives, and
where most things go wrong.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Parts that only watch and react | Each can fail and return without losing work | No single place shows the whole story |
| One API server in front of everything | One place for permissions, checks and records | Without it nothing can change |
| Several control-plane nodes | Changes and repairs survive a lost machine | More machines, and etcd to look after |
| Server-side apply | Conflicts are reported instead of overwritten | You have to decide who owns each field |
| Many namespaces | Clear ownership, easy clean-up | More settings to repeat, and longer names |

## Check yourself

**1. `kubectl apply` prints `created`. What has happened, and what has not?**

<details>
<summary>Answer</summary>

The API server accepted the object and stored it. No Pod has to exist yet, let alone run. Controllers, the
scheduler and a kubelet still have to do their part. Wait for the result with `kubectl rollout status`.

</details>

**2. A Pod is `Pending`. What does it tell you if it has a `FailedScheduling` event, and if it has none?**

<details>
<summary>Answer</summary>

With the event, the scheduler looked and found no suitable node, and the message says why. Without any
event, no scheduler has handled the Pod: it is not running, or the Pod asks for one that does not exist.

</details>

**3. The control plane is down for ten minutes. A container crashes, and a worker node loses power. What is repaired?**

<details>
<summary>Answer</summary>

The container is, by the kubelet on its node. The Pods of the lost node are not. Replacing them needs the
controllers and the scheduler, and they wait until the control plane is back.

</details>

**4. Why did requests fail in our experiment, although every booking Pod was healthy?**

<details>
<summary>Answer</summary>

They used the Service name. One of the two DNS Pods ran on the frozen control-plane node, so about half of
the lookups got no answer. Clients that used the address had no failures. The control plane was not needed
for traffic, but something the traffic depended on lived beside it.

</details>

**5. Your file sets `replicas: 2` and an autoscaler wants seven. What should you do?**

<details>
<summary>Answer</summary>

Decide on one owner. If the autoscaler is in charge, remove `replicas` from the file. Otherwise every apply
pulls the count back to two, with plain `apply` even without telling you.

</details>

## Key points

- The API server is the only door, and etcd the only memory.
- Parts watch for changes and each does one small job. None of them calls the next.
- `created` means stored. The events tell you how far it got.
- Status is a note from a controller. If the controller stops, the note goes stale.
- Apps survive without the control plane, unless something they need, such as DNS, runs on it.
- `kubectl explain` knows every field. Server-side apply knows who set it.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-02
```

If you switched a part off, make sure it is back: `kubectl get pods --namespace kube-system` should show a
scheduler and a controller manager. If one is missing, repeat the command above that moves its file back.

To check everything in this lesson automatically: `bash lessons/02-cluster-anatomy/verify.sh`

## Read more

- [Cluster architecture](https://kubernetes.io/docs/concepts/architecture/)
- [Namespaces](https://kubernetes.io/docs/concepts/overview/working-with-objects/namespaces/)
- [Server-side apply](https://kubernetes.io/docs/reference/using-api/server-side-apply/)
- [Static Pods](https://kubernetes.io/docs/tasks/configure-pod-container/static-pod/)
