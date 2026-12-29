# 03. Pods: the unit Kubernetes runs

[Previous: Cluster anatomy](../02-cluster-anatomy/README.md) | [Course home](../../README.md) | [Next: Deployments](../04-deployments/README.md)

**Time:** 75 minutes | **Runs on:** the course cluster | **You need:** lesson 02

**After this lesson you can** describe what a Pod is and what its containers share, read a Pod's status
correctly, predict when a failing container is tried again, prepare a Pod with an init container and
support it with a sidecar, and look inside a running container that has no shell.

## In plain words

Think of a beehive. Nobody keeps one bee. The unit a beekeeper buys, moves and counts is the hive.

A hive has one entrance, so from outside it has one address. Inside, different bees do different jobs:
foragers bring food, guards watch the door. They share the same honey store, and they find each other
without going outside. Before the bees move in, the beekeeper puts frames in the box. That happens once,
and it has to be finished first.

If one bee dies, the hive carries on and another takes over the job. But if the whole hive is lost, it is
gone, honey included. A beekeeper who wants twelve hives next year needs a plan for replacing them. The
hive will not do that for itself.

A **Pod** is that hive. It holds one container, or a few that must live together. It has one address, it
can have a shared store, and it can have work that must be finished before the others start. And it does
not replace itself.

## Words you will meet

| Word | Meaning |
|---|---|
| Pod | One or more containers that run together on one node and share an address |
| Phase | A one-word summary of a Pod's life: Pending, Running, Succeeded, Failed or Unknown |
| Restart policy | The rule for what happens when a container stops |
| `CrashLoopBackOff` | The state of waiting before a failing container is tried again |
| Init container | A container that must finish before the app starts |
| Sidecar | A helper container that runs next to the app for the life of the Pod |
| Volume | A directory that containers in a Pod can share |
| `emptyDir` | A volume that starts empty and is deleted with the Pod |
| Ephemeral container | A container added to a running Pod to investigate it |

## The problem

In lesson 01 you ran the booking service, and Kubernetes put it in something called a Pod. Why not simply
run the container?

Because real programs come with company. The booking service needs a file prepared before it starts. Its
bookings should be copied somewhere as they arrive. You could build all of that into one image, but then
one team cannot change the copying without rebuilding the other team's app, and when the copier crashes
it takes the app along.

So the pieces should stay separate, yet be placed together, start in the right order, and share files.
That group is what a Pod describes. Pods are also where things go wrong: most of the time you spend
fixing something in Kubernetes, you will be reading the status of a Pod.

## How it works

### One Pod, three containers

[manifests/booking.yaml](manifests/booking.yaml) describes the booking service with its company:

```yaml
spec:
  securityContext:
    runAsUser: 10001             # the same user everywhere, so all containers can use the shared files
  volumes:
    - name: data
      emptyDir: {}
  initContainers:
    - name: prepare              # runs once and must finish before anything below starts
      image: registry.k8s.io/e2e-test-images/busybox:1.37.0-1
      command: ["sh", "-c", "echo '{...}' > /data/bookings.jsonl"]
      volumeMounts:
        - name: data
          mountPath: /data
    - name: journal              # restartPolicy: Always turns an init container into a sidecar
      image: registry.k8s.io/e2e-test-images/busybox:1.37.0-1
      restartPolicy: Always
      command: ["sh", "-c", "exec tail -n +1 -F /data/bookings.jsonl"]
      volumeMounts:
        - name: data
          mountPath: /data
  containers:
    - name: booking
      image: ferry/booking:v1
      env:
        - name: DATA_DIR
          value: /data
      volumeMounts:
        - name: data
          mountPath: /data
```

`prepare` writes the first line of the bookings file. `journal` prints every line that appears in the
file, standing in for a program that would send them elsewhere. `booking` is the app.

![A Pod with one IP address. Step 1: the init container prepare writes the first line of a file in a shared volume, then exits. Step 2: the sidecar journal starts and follows the file. Step 3: the app booking starts, reads the file and appends to it.](images/pod-anatomy.png)

Apply it, and watch the start in another terminal with `kubectl get pods --watch`:

```bash
kubectl create namespace lesson-03
kubectl config set-context --current --namespace lesson-03
kubectl apply -f lessons/03-pods/manifests/booking.yaml
kubectl wait --for=condition=Ready pod/booking --timeout=60s
```

The other terminal shows:

```text
booking   0/2   Pending           0     0s
booking   0/2   Init:0/2          0     0s
booking   0/2   Init:1/2          0     1s
booking   1/2   PodInitializing   0     2s
booking   2/2   Running           0     2s
```

Read it from the top. First the Pod waits for a node. `Init:0/2` means that none of the two entries under
`initContainers` is done. Then `prepare` has finished, then `journal` is running, then the app. The final
`2/2` counts containers that are ready. `prepare` is not among them, because it has already left.

### They share an address

Every Pod gets one IP address, and all its containers use it. So they can reach each other on
`localhost`, as if they ran on the same computer. Here the sidecar asks the app a question:

```bash
kubectl exec booking -c journal -- wget -qO- http://localhost:8080/
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"booking","version":"v1"}
```

`-c` picks the container. Sharing an address has a price as well: two containers in one Pod cannot use
the same port. The exercise is about that.

### They can share files, if you say so

Files are private by default. Each container starts with only what is in its own image. The `volumes`
section creates a shared directory, and each container that lists it under `volumeMounts` can see it. Make
a booking through the app, then read what the sidecar printed:

```bash
kubectl exec booking -c journal -- wget -qO- --post-data= 'http://localhost:8080/bookings?name=Ana'
sleep 2
kubectl logs booking -c journal
```

```text
{"booked":"Ana","pod":"booking"}
{"name":"Crew","at":"2026-06-01T08:00:00Z"}
{"name":"Ana","at":"2026-12-29T11:49:47.126568099Z"}
```

The first line was written by `prepare`, the second by `booking`, and both were read by `journal`. Three
programs that know nothing about each other cooperate through one file.

Note the `runAsUser` line. The app runs as user 10001. If `prepare` had written the file as another user,
the app might not be allowed to add to it. When containers share files, decide which user owns them.

## Preparing and accompanying

### Init containers

Init containers run one after the other, in the order you list them. Each must succeed before the next
one starts. Use them for work that has to be done first: fetching a file, waiting for a database,
changing a setting. The tools they need stay out of your app's image.

If one fails, the kubelet, the agent on the node, tries it again according to the restart policy, and the
app does not start until it succeeds. A Pod that sits at `Init:0/2` for a long time is therefore telling
you exactly where to look: `kubectl logs POD -c INIT-CONTAINER`.

### Sidecars, and why they are init containers with a twist

A helper that should keep running does not fit the rule "must finish first". For years people put such
helpers next to the app under `containers`. That works until the main program is supposed to end. We ran
the same short batch twice, with a helper that never stops. Once it was an ordinary second container, and
once a real sidecar ([manifests/helpers.yaml](manifests/helpers.yaml)). The batch takes three seconds, and
stopping the sidecar up to thirty more:

```bash
kubectl apply -f lessons/03-pods/manifests/helpers.yaml
sleep 60
kubectl get pods helper-as-container helper-as-sidecar
```

```text
NAME                  READY   STATUS      RESTARTS   AGE
helper-as-container   1/2     NotReady    0          74s
helper-as-sidecar     0/2     Completed   0          74s
```

In the first Pod the batch is long finished, but the helper is still
running, so the Pod never ends. Anything waiting for that Pod waits forever.

The proper way is an entry under `initContainers` with its own `restartPolicy: Always`. Three things
follow from that one line:

- it starts **before** the app, in list order, and the next entry only waits until it has started;
- it keeps running, and is restarted by itself if it crashes;
- it is stopped **after** the app, and does not keep the Pod alive.

This is stable since Kubernetes 1.33.

## Reading a Pod's status

[manifests/endings.yaml](manifests/endings.yaml) starts three Pods that run one batch each and then exit.
One succeeds. Two fail, of which one has `restartPolicy: Never` and the other `restartPolicy: Always`:

```bash
kubectl apply -f lessons/03-pods/manifests/endings.yaml
sleep 20
kubectl get pods batch-fails batch-ok batch-retries
kubectl get pods batch-fails batch-ok batch-retries -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
```

```text
NAME            READY   STATUS      RESTARTS      AGE
batch-fails     0/1     Error       0             21s
batch-ok        0/1     Completed   0             21s
batch-retries   0/1     Error       2 (18s ago)   20s

NAME            PHASE
batch-fails     Failed
batch-ok        Succeeded
batch-retries   Running
```

Compare the last lines. `batch-retries` fails every single time, and its phase is **Running**. That is not
a mistake. The **phase** describes the Pod, not the health of what is inside:

| Phase | Meaning |
|---|---|
| Pending | Accepted, but not everything is set up: waiting for a node, an image or an init container |
| Running | Placed on a node, and at least one container is running, starting or restarting |
| Succeeded | Every container ended well, and none will be restarted |
| Failed | Every container ended, at least one of them badly, and none will be restarted |
| Unknown | The node cannot be asked |

The `STATUS` column is something else: a hint that `kubectl` puts together from the phase, the reason a
container is waiting, and whether the Pod is being deleted. `Completed`, `CrashLoopBackOff` and
`Terminating` are not phases. This matters in scripts and alerts. One that only checks for
`phase=Running` will report `batch-retries` as fine. Look at whether the Pod is **ready**, and at its
restarts.

### The restart policy

| Policy | Container ends well | Container fails | Typical use |
|---|---|---|---|
| `Always` (default) | Restart | Restart | Services |
| `OnFailure` | Leave it | Restart | Batch work that can be tried again |
| `Never` | Leave it | Leave it | Batch work where each attempt should be a fresh Pod |

A restart happens inside the same Pod, on the same node. The Pod keeps its name, address and volumes. Only
the container is new. Since 1.35 a single container can also have its own policy and rules based on its
exit code. That is beta and switched on by default.

## How long until the next attempt?

A container that crashes at once would keep a node busy if it were restarted without a pause. So the
kubelet waits, and doubles the wait each time. The documentation says 10 seconds, then 20, then 40, up to
a limit of five minutes. We measured it with a container that writes the time to a volume and then fails
([manifests/crash-loop.yaml](manifests/crash-loop.yaml)). Files in an `emptyDir` survive a container
restart, so the last attempt can print the start times of all of them:

```bash
kubectl apply -f lessons/03-pods/manifests/crash-loop.yaml
sleep 40
kubectl logs crash-loop
```

After 40 seconds you see three or four start times, as seconds on the system clock. Subtract them. Read on
and come back for more: the seventh attempt came after five and a half minutes. These were our gaps:

| Attempt | Seconds since the previous one | Seconds since the first |
|---|---|---|
| 2 | 1 | 1 |
| 3 | 12 | 13 |
| 4 | 23 | 36 |
| 5 | 52 | 88 |
| 6 | 83 | 171 |
| 7 | 162 | 333 |

The first restart is immediate. After that the wait doubles, plus a little time for the kubelet to notice
and start the container.

This table explains a common puzzle. You fix the cause outside the Pod, a missing database for example,
and nothing happens. The Pod is not broken. It is waiting, for up to five minutes. **`CrashLoopBackOff` is
the name of that wait, not the name of a problem.** The problem is in the log of the last attempt. While
the Pod waits, that is the plain `kubectl logs crash-loop` you just ran. Once a new attempt is running, the
crash is one step back, and you add `--previous`. Asking for `--previous` while the Pod waits gave us
`unable to retrieve container logs`. If one form fails, try the other.

To skip the wait, delete the Pod and let its Deployment make a new one. The count starts again from
scratch. It also resets by itself after a container has run for ten minutes without trouble.

## The app has no shell

Sooner or later you want to look inside a container. `kubectl exec` runs a command in it:

```bash
kubectl exec -it booking -c booking -- sh
```

```text
OCI runtime exec failed: exec failed: unable to start container process: exec: "sh": executable file
not found in $PATH
```

`ls` fails in the same way. Nothing is wrong with the cluster. Our image was built `FROM scratch`, which
means from nothing: it holds a single file, the booking program. `exec` can only start programs that
exist in the image, and there are none. (`exec` worked on `journal` earlier, because that image has
tools.)

This is on purpose. An image without a shell is small, and gives an intruder very little to work with. But
you still need to look. So bring your own tools, in an **ephemeral container** (stable since 1.25):

```bash
kubectl debug -it booking --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 \
  --target=booking --profile=general -- sh
```

You are now inside the Pod with a toolbox. `--target=booking` lets you see the processes of that
container:

```text
~ $ ps
PID   USER     TIME  COMMAND
    1 10001     0:00 /booking
   27 10001     0:00 sh
   40 10001     0:00 ps
```

You share the Pod's address, so `wget -qO- localhost:8080` reaches the app. And through its process you
can even see its files, which is not obvious:

```text
~ $ ls /proc/1/root/
booking       dev           proc          product_uuid  var
data          etc           product_name  sys
~ $ ls -l /proc/1/root/data
-rw-r--r--    1 10001    root            97 Dec 29 11:49 bookings.jsonl
```

`/proc/1/root` is the file system as process 1, the app, sees it. Type `exit` to leave.

Three things to know before you use this at work. The app was not restarted: the Pod still showed `2/2`
with 0 restarts. An ephemeral container cannot be taken away again, only stopped, and asking for its
removal gives `existing ephemeral containers "debugger-99c9p" may not be removed`. It stays listed until the Pod is
deleted. And it needs its own permission, which the usual `edit` role does not include (lesson 14).

If the app crashes too quickly to look at, `kubectl debug POD --copy-to=NAME` makes a copy of the Pod that
you can change.

## A Pod is almost fixed

Try to give the running Pod a new setting, and the API server refuses:

```text
The Pod "booking" is invalid: spec: Forbidden: pod updates may not change fields other than
`spec.containers[*].image`,`spec.initContainers[*].image`,`spec.activeDeadlineSeconds`, ...
```

The image is one of the few things you may change:

```bash
kubectl set image pod/booking booking=ferry/booking:v2
sleep 6
kubectl get pod booking
```

```text
NAME      READY   STATUS    RESTARTS     AGE
booking   2/2     Running   1 (6s ago)   37s
```

It is the same Pod: same identity, same address, and Ana's booking was still in the shared file. The
container was replaced, which cost a short interruption. CPU and memory can also be changed on a running
Pod, through a separate door (lesson 08). For everything else you need a new Pod, and that is one reason
why something else should make Pods for you.

## Why you rarely create a Pod yourself

A Pod is placed on a node once, and never moves. If the node dies, the Pod is lost with it. We ran a bare
Pod called `lonely` next to a Deployment with three copies, and froze the node that held `lonely` and two
of those copies. After 352 seconds Kubernetes gave up on that node. Once the node was back, this was the
result:

```text
NAME                       READY   STATUS      AGE     NODE
booking-6dffb6dc78-2g4hs   1/1     Running     70s     ferry-worker
booking-6dffb6dc78-4lx2k   1/1     Running     7m21s   ferry-worker
booking-6dffb6dc78-6vv65   1/1     Running     70s     ferry-worker
booking-6dffb6dc78-gmtvr   0/1     Completed   7m21s   ferry-worker2
booking-6dffb6dc78-s655c   0/1     Completed   7m21s   ferry-worker2
lonely                     0/1     Completed   7m3s    ferry-worker2
```

All three Pods from the lost node were stopped for good and are about to be removed. The Deployment had
already started two new ones elsewhere. For `lonely` nobody did anything.

A deleted Pod does not come back either:

```text
pod "batch-ok" deleted from lesson-03 namespace
Error from server (NotFound): pods "batch-ok" not found
```

So you describe the Pod, and let a **controller** create it from that description:

| You need | Use | Lesson |
|---|---|---|
| A service that keeps running, any number of equal copies | Deployment | 04 |
| Copies with their own name and disk | StatefulSet | 09 |
| Work that ends | Job, CronJob | 10 |
| One copy on every node | DaemonSet | 10 |

Each of these contains a `template`, and that template is a Pod description exactly like the ones here.
What you learned in this lesson stays useful in all of them. Create a bare Pod for a quick experiment,
and for nothing that matters.

## Design guidance

**One Pod or two?** Ask whether the containers must run on the same machine and share the same fate. A
helper that reads the app's files belongs in the Pod. A database does not: it should not be scaled,
moved and restarted together with the app. If you want three copies of the app but one of the other part,
they are two Pods.

- **One main program per container.** Then a crash is visible, and logs do not mix.
- **Write logs to standard output.** `kubectl logs` and every log collector read them from there.
- **Use a native sidecar for helpers**, not a second ordinary container.
- **Let a program crash when it cannot work.** A clear message and an exit code are easier to act on than
  a process that hangs. Kubernetes will try again.
- **Keep shells out of production images** and practise `kubectl debug` before you need it.
- **Treat `emptyDir` as scratch space.** It survives a container restart, but not the Pod.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `CrashLoopBackOff` | The program ends soon after starting | `kubectl logs POD`, or with `--previous` if it is running again, then the exit code in `kubectl describe pod` |
| `kubectl logs` shows nothing wrong, but the Pod is `1/2` | You are reading the first container, not the failing one | Add `-c NAME`, or `--all-containers --prefix` |
| Stuck at `Init:0/1` | An init container fails or waits | `kubectl logs POD -c INIT-CONTAINER` |
| `ImagePullBackOff` with `429 Too Many Requests` | The image registry limits anonymous downloads | Sign in to the registry, or copy the image to one of your own |
| `"sh": executable file not found in $PATH` | The image has no shell | `kubectl debug` with `--target` |
| `pod updates may not change fields other than` | Most of a running Pod is fixed | Change the template in the Deployment instead |
| A batch Pod never completes | A helper runs as an ordinary container | Make it a sidecar under `initContainers` |

The `429` line is from our own test run. While preparing this lesson we used an image from Docker Hub, and
one of our nodes was refused. The manifests now use the registry of the Kubernetes project.

## Break it, then fix it

The team wants to try version 2 next to version 1 and puts both into one Pod
([manifests/broken.yaml](manifests/broken.yaml)):

```bash
kubectl apply -f lessons/03-pods/manifests/broken.yaml
sleep 8
kubectl get pod preview
kubectl logs preview
```

```text
NAME      READY   STATUS   RESTARTS     AGE
preview   1/2     Error    1 (7s ago)   8s
```

The logs look perfectly healthy, and yet one of two containers keeps failing. Find out which one and why,
and make the Pod reach `2/2`.

<details>
<summary>Hint</summary>

`kubectl logs` printed a line you may have missed: `Defaulted container "current" out of: current, next`.
You have only read half of the story. The app reads its port from an environment variable called `PORT`.

</details>

<details>
<summary>Solution</summary>

Ask for the other container:

```bash
kubectl logs preview -c next
```

```text
{"level":"INFO","msg":"listening","address":":8080","version":"v2"}
{"level":"INFO","msg":"ready","version":"v2","pod":"preview"}
{"level":"ERROR","msg":"server stopped","error":"listen tcp :8080: bind: address already in use"}
```

Containers in a Pod share one address, so they share one set of ports. `current` took 8080 first. Give the
second container another port:

```yaml
    - name: next
      image: ferry/booking:v2
      env:
        - name: PORT
          value: "8081"
```

You must delete the Pod before applying the corrected file, because environment variables cannot be
changed on a running Pod. The better answer, though, is not to do this at all. Two versions of a service
do not share a fate, so they should be two Pods, each with its own address and its own port 8080.

Did you notice that the failing container wrote `ready` a moment before it died? Never judge a container
by one cheerful line.

</details>

## The story so far

The booking service now has its file prepared before it starts and a helper that follows every booking.
You can tell a Pod that is waiting from one that is failing, and you can look inside an image that has no
shell. Still missing: this Pod is alone. If it is deleted, or its node dies, the service is gone, and the
bookings with it. Lesson 04 gives it a Deployment that replaces what is lost.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Several containers in one Pod | Shared address and files, one fate | They scale and move together, and share ports |
| Init container | Preparation tools stay out of the app image | A slower start, and one more thing that can block it |
| Native sidecar | Right order of start and stop, batches can finish | Needs Kubernetes 1.29 or newer |
| Image without a shell | Small, less to attack and to patch | You need `kubectl debug` and permission to use it |
| `restartPolicy: Never` | Every attempt is kept and can be inspected | Something else must create the next attempt |

## Check yourself

**1. Two containers are in the same Pod. What do they share, and what not?**

<details>
<summary>Answer</summary>

They share the IP address and the ports, so they reach each other on `localhost`. They run on the same
node and are placed and deleted together. Files are not shared unless you mount the same volume in both.
Processes are not visible to each other by default.

</details>

**2. A Pod has been in `CrashLoopBackOff` for ten minutes. You repair the cause, and nothing changes. Why?**

<details>
<summary>Answer</summary>

The kubelet is waiting before the next attempt, and by now that wait is five minutes. Either be patient,
or delete the Pod so that its controller makes a new one with a fresh count.

</details>

**3. Your monitoring checks that every Pod has phase `Running`. What does it miss?**

<details>
<summary>Answer</summary>

Pods whose containers crash again and again, such as `batch-retries`, and Pods that run but are not ready.
Both have the phase `Running`. Check readiness and the number of restarts instead.

</details>

**4. Why is a log shipper better as a native sidecar than as a second ordinary container?**

<details>
<summary>Answer</summary>

It starts before the app, so the first lines are not missed, and stops after it, so the last lines are
not lost. And in a Pod that should end, it does not keep the Pod alive.

</details>

**5. `kubectl exec POD -- sh` says that the file is not found. Is the Pod broken?**

<details>
<summary>Answer</summary>

No. The image simply contains no `sh`. Use `kubectl debug` with an image that has tools, and `--target` to
see the processes of the container you are interested in.

</details>

**6. You change the image of a running Pod. Is it still the same Pod?**

<details>
<summary>Answer</summary>

Yes. The container is replaced, and the restart count goes up by one, but the Pod keeps its identity,
address and volumes. A Deployment works differently: it creates new Pods (lesson 04).

</details>

## Key points

- A Pod is one or more containers with one address, one node and one fate.
- Init containers finish first. Sidecars start before the app and stop after it.
- The phase says little about health. Look at readiness and restarts.
- `CrashLoopBackOff` is a wait that doubles from 10 seconds to 5 minutes. The cause is in the log of the
  last attempt.
- When an image has no shell, bring one with `kubectl debug`.
- Pods do not replace themselves. Let a controller create them.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-03
```

To check everything in this lesson automatically: `bash lessons/03-pods/verify.sh`

## Read more

- [Pod lifecycle](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/)
- [Init containers](https://kubernetes.io/docs/concepts/workloads/pods/init-containers/) and [sidecar containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/)
- [Debug running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/)
