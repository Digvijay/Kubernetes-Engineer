# 18. Troubleshooting: from symptom to cause

[Previous: Observability](../17-observability/README.md) | [Course home](../../README.md) | [Next: Helm and Kustomize](../19-helm-kustomize/README.md)

**Time:** 2 to 3 hours, and worth splitting in two | **Runs on:** the course cluster | **You need:** lessons 04 to 08, 16 and 17

**After this lesson you can** take a vague complaint such as "the site is down", find the layer that is
broken with a handful of commands, prove the cause before you change anything, and fix it. You will have
done it ten times.

## In plain words

A good detective does not walk into a room and shout a name. She first asks what is different from
yesterday. Then she works through the house in order: was the front door locked, was the window open,
was anybody at home? Each answer rules out half of the story. She picks up nothing until it has been
photographed, because a moved chair can no longer tell her anything. Only when one explanation fits all
the evidence does she say it aloud, and then she tests it.

The bad detective moves the furniture first. By accident the trouble stops. Nobody knows why, so next
week it is back.

Kubernetes is a pleasant place for detective work, because it writes down nearly everything it does and
why it could not do more. Most of the skill is in asking in the right order. This lesson gives you the
order, and then ten cases to practise on.

## Words you will meet

| Word | Meaning |
|---|---|
| Symptom | What somebody notices: "it does not load" |
| Cause | The thing which, once corrected, makes the symptom go away and stay away |
| Layer | One step on the way from your file to an answered request |
| Exit code | The number a program leaves behind when it stops; 0 means "all went well" |
| Back-off | A growing pause before Kubernetes tries the same thing again |
| OOM | Out of memory: the kernel stops a container that goes over its memory limit |
| EndpointSlice | The list of Pod addresses behind a Service |
| Ephemeral container | A temporary container added to a running Pod to look around |

## The problem

The price service of our ferry company gives no answer. Three colleagues have looked at it. One
restarted the Pods. One raised the memory limit, because that had helped last time. One blames the
network. It still does not work, and there are now three changes to undo.

All three acted before they looked. Below you will meet three faulty services that give a customer
exactly the same message:

```text
wget: can't connect to remote host (10.96.23.249): Connection refused
wget: can't connect to remote host (10.96.244.17): Connection refused
wget: can't connect to remote host (10.96.81.202): Connection refused
```

They have three different causes and three different fixes. Nothing in the message tells them apart. One
command does.

## How it works: a method

First set up the scene. The `tools` Pod lets you ask questions from inside the cluster, as a customer
would. The booking service from lesson 04 is healthy and serves as an example, until somebody changes it
by hand:

```bash
kubectl create namespace lesson-18
kubectl config set-context --current --namespace lesson-18
cd lessons/18-troubleshooting
kubectl apply -f manifests/tools.yaml -f ../04-deployments/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl scale deployment/booking --replicas=2
sleep 10          # until the third Pod has gone
```

**1. What changed?** Something that worked yesterday and fails today was changed: by a release, by a
person, by an expired certificate or by growth. Ask before you search:

```bash
kubectl rollout history deployment/booking                     # was there a new version?
kubectl events --types=Warning                                 # what is Kubernetes unhappy about?
kubectl diff -f ../04-deployments/manifests/booking.yaml       # does the cluster still match the file?
```

`kubectl diff` shows the change that was made in the cluster but not in the file:

```text
-  replicas: 2
+  replicas: 3
```

Kubernetes also records which tool changed an object, and for most changes when:

```bash
kubectl get deployment booking -o json --show-managed-fields |
  jq -r '.metadata.managedFields[] | [.manager, .subresource, .time] | @tsv'
```

```text
kubectl                     scale
kubectl-client-side-apply            2026-12-29T14:57:29Z
kube-controller-manager     status   2026-12-29T14:57:30Z
```

The line with `scale` is the change made by hand.

**2. Which layer?** A request succeeds only if a whole chain holds: the Pod exists, has a node, has its
image, stays up, is ready, is found by the Service, and its name resolves. Walk along the chain and stop
at the first broken link. Whatever lies behind it cannot work yet, so do not waste time there.

**3. Evidence before action.** Write down what you see before you change something. Deleting a Pod
deletes its logs (lesson 17). Then say what you believe in one sentence, "the probe asks the wrong
port", and find an observation that would prove it wrong.

**4. One change at a time, then look again.** If it did not help, undo it.

**5. Fix the file.** A correction made with `kubectl` lasts until the next deployment.

### The path

![Eight questions in order: does a Pod exist, has it a node, is the image there, does it stay up, is it ready, does the Service find it, does the name resolve, and last, look inside the app. Stop at the first no. The table below has the details.](images/path.png)

One command answers the first five questions at a glance:

```bash
kubectl get deployment,replicaset,pod
```

| Question | What "no" looks like | Command that says why |
|---|---|---|
| 1. Does a Pod exist? | No Pod in the list | `kubectl events`, look at the ReplicaSet |
| 2. Does it have a node? | `Pending` | `kubectl describe pod`, last event |
| 3. Is the image there? | `ErrImagePull`, `ImagePullBackOff` | `kubectl describe pod`, the end of the message |
| 4. Does it stay up? | `Error`, `Completed`, `CrashLoopBackOff`, `OOMKilled` | `kubectl logs`, and the exit code |
| 5. Is it ready? | `Running`, but `0/1` | `kubectl describe pod`, `Unhealthy` events |
| 6. Does the Service find it? | Pods are fine, customers get an error | `kubectl get endpointslices` |
| 7. Does the name resolve? | `bad address`, `NXDOMAIN` | `nslookup` from inside a Pod |
| 8. Is the app itself healthy? | An answer comes, but a wrong one | Logs, metrics, `kubectl debug` |

## Reading the evidence

Before you open the cases, here are the clues that people misread most often.

### The STATUS column shows a moment, not a diagnosis

Everybody knows `CrashLoopBackOff`. We watched a Pod that fails at once, second by second:

```text
2s    0/1 Error              1
17s   0/1 CrashLoopBackOff   1
20s   1/1 Running            2
21s   0/1 Error              2
49s   0/1 CrashLoopBackOff   2
51s   1/1 Running            3
52s   0/1 Error              3
102s  0/1 CrashLoopBackOff   3
103s  0/1 Error              4
```

The last column is the number of restarts. In 150 seconds the famous word was visible for about six.
Most of the time the Pod said `Error`, and for three seconds it even said `1/1 Running`. So do not wait
for a particular word, and do not trust one look. **The `RESTARTS` column tells the truth.** Notice also
how the pauses grow. The kubelet waits at least 10, 20, 40 seconds and so on, up to five minutes, and
needs a little longer to act, which is why our gaps were 15, 28 and 50. After you fix something that is
outside the Pod, such as a ConfigMap, it may take that long before the next attempt. A
`kubectl rollout restart` skips the wait.

### Exit codes

`kubectl describe pod` shows the exit code of the container under `State` or `Last State`. These are the
ones that you will meet, each reproduced on the course cluster:

| Code | Meaning | Look at |
|---|---|---|
| 0, `Completed` | The program ended by itself, or stopped politely when asked | Is it meant to keep running? Did a liveness probe stop it? |
| 1, or another small number | The program gave up | Its log |
| 127 | The shell did not find the command | `command` and `args`, the image |
| 128 with `RunContainerError` | The container could not even start | The message in `describe`: often a wrong path |
| 137, `OOMKilled` | Went over its memory limit | `resources.limits.memory` |
| 137, `Error` | Did not stop in time and was killed | Liveness probe, `terminationGracePeriodSeconds` |
| 143 | Stopped by the ordinary stop signal | Who asked for it? See the events |

Codes above 128 mean "128 plus the number of a signal": 9 is kill, 15 is terminate.

### `--previous`, or not?

While a container waits in back-off, the dead one is still the *current* one. Then plain `kubectl logs`
shows the crash, and `--previous` failed for us with `unable to retrieve container logs`. Once the
container is running again, the crash is in `--previous`. Try both.

### Image messages: read the end

| The end of the message | Meaning |
|---|---|
| `...busybox:1.37.0-l: not found` | The registry answers, this tag does not exist |
| `pull access denied, repository does not exist or may require authorization` | A wrong name or missing credentials; the registry will not say which |
| `401 Unauthorized` | Credentials are missing or wrong (`imagePullSecrets`) |
| `lookup registry.ferry.example ...: no such host` | A typing error in the registry's name, or DNS on the node |
| `429 Too Many Requests` | Docker Hub's limit for anonymous downloads. We ran into it while writing this course |

In the last case nothing is wrong with your file. Sign in, or keep copies of the images you depend on in
your own registry.

### When the container has no shell

The booking image contains one file and nothing else, which is good for security and awkward now:

```text
exec: "sh": executable file not found in $PATH
```

`kubectl debug` adds a temporary container with tools to the running Pod. With `--target` it sees the
app's processes, and it shares the Pod's network:

```bash
kubectl debug -it "$(kubectl get pod -l app=booking -o name | head -1)" --target=booking \
  --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 -- sh -c 'ps; netstat -ltn; sleep 2'
```

```text
    1 10001     0:00 /booking
...
Proto Recv-Q Send-Q Local Address           Foreign Address         State
tcp        0      0 :::8080                 :::*                    LISTEN
```

The first line is the app, seen from the other container. The last one is worth remembering: it shows
the port on which the app **really** listens, whatever the YAML says. Use only `sh` as the command to
look around by hand.

## Nine cases

Remove the example first, because one of the cases brings its own booking service:

```bash
kubectl delete -f ../04-deployments/manifests/booking.yaml
```

For each case: apply the file, give it about 20 seconds, look, form a theory, **then** open the
solution. Do not read the YAML first. In real life it has 400 lines, and the cluster will tell you which
one matters.

The solutions use a quick `kubectl` command so that you can go on. In real work, change the file and
apply it.

### Case 1. "The command said created. There is nothing there."

```bash
kubectl apply -f manifests/case-1.yaml
kubectl get pods -l app=timetable
```

There is no Pod, so there is no log and no Pod event. Where else can you look?

<details>
<summary>Solution</summary>

Go one step up the chain. The Deployment created a ReplicaSet, and the ReplicaSet creates the Pods:

```text
22s (x14 over 64s)   Warning   FailedCreate   ReplicaSet/timetable-f5c9f68b5   Error creating: pods "timetable-f5c9f68b5-" is forbidden:
  error looking up service account lesson-18/timetable: serviceaccount "timetable" not found
```

The API server refused the Pod. Your `apply` succeeded, because only the Deployment was checked at that
moment. A used-up quota, a Pod Security rule (lesson 15) or a broken admission webhook look the same: a
Deployment at `0/1` and no Pods.

**Fix:** create what is missing. Kubernetes keeps trying, with growing pauses, so the Pod appears after
a while.

```bash
kubectl create serviceaccount timetable
kubectl rollout status deployment/timetable
```

</details>

### Case 2. "It has been starting for ten minutes."

```bash
kubectl apply -f manifests/case-2.yaml
kubectl get pods -l app=tickets
```

<details>
<summary>Solution</summary>

`Pending` with no node means that the scheduler found no place. Its event gives the reason for every
node:

```text
0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 Insufficient cpu. preemption: 0/3 nodes are
available: 3 Preemption is not helpful for scheduling.
```

One node is the control plane, which does not accept ordinary Pods. The two workers do not have enough
CPU. Look at what the Pod asks for: `cpu: "200"`, two hundred processors. The author meant `200m`, a
fifth of one.

**Fix:**

```bash
kubectl set resources deployment/tickets --requests=cpu=200m
kubectl rollout status deployment/tickets
```

Other words in the same event point elsewhere: `didn't match Pod's node affinity/selector` to a wrong
label (lesson 12), and `unbound immediate PersistentVolumeClaims` to storage (lesson 09).

</details>

### Case 3. "Same file as yesterday, I only moved to the newer image."

```bash
kubectl apply -f manifests/case-3.yaml
sleep 20
kubectl get pods -l app=harbour
```

<details>
<summary>Solution</summary>

```text
Failed to pull image "registry.k8s.io/e2e-test-images/busybox:1.37.0-l": rpc error: code = NotFound desc = ...
registry.k8s.io/e2e-test-images/busybox:1.37.0-l: not found
```

The registry was reached and answered, so this is neither network nor permission. The tag does not
exist. Look closely: it ends in the letter l, not the digit 1.

**Fix:**

```bash
kubectl set image deployment/harbour harbour=registry.k8s.io/e2e-test-images/busybox:1.37.0-1
kubectl rollout status deployment/harbour
```

</details>

### Case 4. "It starts, it stops, it starts, it stops."

```bash
kubectl apply -f manifests/case-4.yaml
sleep 20
kubectl get pods -l app=checkin
```

<details>
<summary>Solution</summary>

The container ran and gave up with exit code 1, so the app itself knows why. Ask it with
`kubectl logs deployment/checkin`:

```text
{"time":"...","level":"INFO","msg":"listening","address":":8080","version":"v1"}
{"time":"...","level":"ERROR","msg":"not a number of seconds","variable":"STARTUP_SECONDS","value":"2s"}
```

The setting must be a plain number. A good error message names the setting and the value it received, as
this one does.

**Fix:**

```bash
kubectl set env deployment/checkin STARTUP_SECONDS=2
kubectl rollout status deployment/checkin
```

</details>

### Case 5. "The monthly report worked all year. In December it never finishes."

```bash
kubectl apply -f manifests/case-5.yaml
sleep 20
kubectl get pods -l app=report
kubectl logs deployment/report
```

<details>
<summary>Solution</summary>

The log says `loading 40 MB of bookings` and then nothing. No error, no goodbye. A program that is
killed cannot write why. The state in `kubectl describe pod` can:

```text
Last State:     Terminated
  Reason:       OOMKilled
  Exit Code:    137
```

The limit is 16 MiB and December needs more. The program did not change; the data grew.

**Fix:**

```bash
kubectl set resources deployment/report --limits=memory=128Mi
kubectl rollout status deployment/report
```

First ask whether the need is real. If memory grows for ever, a higher limit only delays the crash.

</details>

### Cases 6, 7 and 8. Three times "connection refused"

```bash
kubectl apply -f manifests/case-6.yaml -f manifests/case-7.yaml -f manifests/case-8.yaml
kubectl rollout status deployment/weather
kubectl rollout status deployment/maps
for name in prices weather maps; do
  kubectl exec tools -- wget -qO- -T 3 http://$name/
done
```

These are the three services from the beginning of this lesson. Find three causes. Compare the two
lists: `kubectl get pods` and `kubectl get endpointslices`.

<details>
<summary>Hint</summary>

```bash
kubectl get endpointslices -o custom-columns='SERVICE:.metadata.labels.kubernetes\.io/service-name,PORT:.ports[*].port,ADDRESS:.endpoints[*].addresses[0],READY:.endpoints[*].conditions.ready'
```

</details>

<details>
<summary>Solution</summary>

One table shows all three faults:

```text
SERVICE   PORT     ADDRESS       READY
maps      80       10.244.2.52   true
prices    8080     10.244.2.51   false
weather   <none>   <none>        <none>
```

**Case 6, `prices`: an address that is not ready.** The Pod is `Running` but `0/1`, and the event says
why:

```text
Readiness probe failed: Get "http://10.244.2.51:80/readyz": dial tcp 10.244.2.51:80: connect: connection refused
```

The probe asks port 80, and the app listens on 8080. Fix:

```bash
kubectl patch deployment prices --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/readinessProbe/httpGet/port","value":8080}]'
```

**Case 7, `weather`: no address at all.** The Pod is `1/1`. The Service just does not find it, because
its selector says `app: wheather`. Compare `kubectl get service weather -o wide` with
`kubectl get pods --show-labels`. Kubernetes cannot warn you: a selector that matches nothing is
allowed. Fix:

```bash
kubectl set selector service/weather app=weather
```

**Case 8, `maps`: a ready address with the wrong port.** Pod and Service agree, and traffic is sent to
port 80, where nobody listens. Going past the Service proves it:

```bash
ip=$(kubectl get pod -l app=maps -o jsonpath='{.items[0].status.podIP}')
kubectl exec tools -- wget -qO- -T 3 "http://$ip:8080/"     # answers
kubectl exec tools -- wget -qO- -T 3 "http://$ip:80/"       # Connection refused
```

Fix the Service's `targetPort`:

```bash
kubectl patch service maps --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":8080}]'
```

</details>

**A trap in the tool itself.** Without the extra columns, `kubectl get endpointslices` prints this for
`prices`:

```text
NAME            ADDRESSTYPE   PORTS     ENDPOINTS     AGE
prices-f7vql    IPv4          8080      10.244.2.51   64s
```

It looks healthy. The default view lists every address, **including those that are not ready** and get
no traffic. "The Service has an endpoint" is therefore not proof. Check the `READY` value with the
command from the hint, or with `kubectl describe endpointslice`.

### Case 9. "Security locked down the kiosk. It may still talk to booking, but it cannot."

```bash
kubectl apply -f manifests/case-9.yaml
kubectl rollout status deployment/booking
kubectl rollout status deployment/kiosk
sleep 10          # a NetworkPolicy needs a moment to reach a new Pod
kubectl exec deployment/kiosk -- wget -qO- -T 5 http://booking/
```

<details>
<summary>Solution</summary>

`wget: bad address 'booking'` means that the name was not translated into an address. Three tests narrow
it down:

| Test | Result | So |
|---|---|---|
| `kubectl exec tools -- nslookup booking.lesson-18.svc.cluster.local` | Finds the address | The name and the DNS server are fine |
| `kubectl exec deployment/kiosk -- nslookup booking` | `connection timed out; no servers could be reached` | The kiosk cannot reach DNS |
| `kubectl exec deployment/kiosk -- wget -qO- http://<address of the Service>/` | Works | Booking itself is allowed |

The NetworkPolicy allows traffic to booking and nothing else. Asking DNS is traffic too, so it is
blocked (lesson 16).

**Fix:** also allow port 53 to the cluster's DNS Pods.

```bash
kubectl apply -f manifests/case-9-fixed-policy.yaml
sleep 5
kubectl exec deployment/kiosk -- wget -qO- -T 5 http://booking/
```

**How to tell a wrong name from an unreachable DNS server.** `wget` prints the same `bad address` for
both. The time differs: a name that does not exist was refused within a few seconds, the blocked one
took twenty. `nslookup` is clearer: `NXDOMAIN` means "I asked, there is no such name", a time-out means
"nobody answered". The usual reason for `NXDOMAIN` is a Service in another namespace, which needs
`name.namespace`.

</details>

## When a node goes quiet

This one has no file. Choose a worker and stop its **kubelet**, the agent that runs Pods on a node and
reports to the control plane. On the course cluster a node is a container:

```bash
kubectl scale deployment/booking --replicas=4
kubectl rollout status deployment/booking
docker exec ferry-worker2 systemctl stop kubelet
kubectl wait --for=condition=Ready=Unknown node/ferry-worker2 --timeout=120s
kubectl get nodes
kubectl get pods -l app=booking -o wide
```

After 47 seconds, ours changed to `NotReady`. The Pods straight after that:

```text
NAME                       READY   STATUS    RESTARTS   AGE   NODE
booking-766c87b99c-k7bf4   1/1     Running   0          80s   ferry-worker2
booking-766c87b99c-kjpjl   1/1     Running   0          80s   ferry-worker
booking-766c87b99c-txvc5   1/1     Running   0          8m24s ferry-worker
booking-766c87b99c-xzkrs   1/1     Running   0          80s   ferry-worker2
```

Four healthy Pods, it seems, two of them on a node that nobody can reach. `kubectl get pods` shows the
**last thing that was reported**, and the reporter is silent. The EndpointSlices already know better:
both addresses on that node were marked not ready, so customers were not sent there.
`kubectl describe node` gives the reason:

```text
Ready   Unknown   ...   NodeStatusUnknown   Kubelet stopped posting node status.
```

The control plane cannot see whether the machine burnt down or only the agent stopped. In our case the
containers were still running, and one of them even answered when asked directly.

It took almost six minutes from the stop until replacements were created on the other worker. Kubernetes
waits five minutes before it gives up on a silent node (each Pod tolerates it for 300 seconds by
default), because moving everything after a short network problem would do more harm.

On a real node, check the machine, the agent (`systemctl status kubelet`), its log
(`journalctl -u kubelet`), the container runtime and the disk. Here, start the agent again:

```bash
docker exec ferry-worker2 systemctl start kubelet
```

The node was `Ready` two seconds later.

## Design guidance

- **Make the evidence last.** Logs and metrics off the node, or the detective arrives at an empty room.
- **Give the app a version** in its log and its metrics.
- **Write down what happened** after each incident: symptom, evidence, cause.
- **Limit who can use `kubectl debug` and `exec`.** They give access to the app's memory, files and
  secrets (lesson 14).

### When not to investigate first

If customers are affected and a release has just gone out, **roll back first** and search afterwards.
Before you do, save the output of `kubectl describe pod` and `kubectl logs` in a file.

## Common mistakes

| What people do | What happens | Better |
|---|---|---|
| Delete the Pod to "restart" it | Its logs are gone, and the new Pod has the same fault | Copy logs and `describe` output first |
| Look only at the `STATUS` column | It says `Running` during a crash loop and on a dead node | Read `RESTARTS`, the events and `kubectl get nodes` |
| "The Service has endpoints, so it is not that" | The list includes addresses that are not ready | Check the `READY` condition and the port |
| Test with `kubectl port-forward` | It goes directly to one Pod, past readiness, the Service's address and network policies | Test from another Pod, through the Service |
| Fix the cluster and forget the file | The fault is back after the next deployment | `kubectl diff`, then fix the file |

## Break it, then fix it

The final case has **three faults, one behind the other**. Each fix reveals the next.

```bash
kubectl apply -f manifests/broken.yaml
sleep 20
kubectl exec tools -- wget -qO- -T 3 http://lounge/
```

You are finished when the last command prints `"greeting":"Welcome to the lounge"`. Follow the path from
question 1, and write down your evidence for each fault before you change anything.

<details>
<summary>Hint</summary>

First fault: the status is `CreateContainerConfigError`; read the last event. Second: the container
restarts, but its exit code is 0 and its log says `stopped cleanly`, so ask who told it to stop. Third:
the Pod is `1/1`, so continue with question 6.

</details>

<details>
<summary>Solution</summary>

**Fault 1.** `Error: couldn't find key greeting in ConfigMap lesson-18/lounge`. The key is called
`GREETING`, and keys are case-sensitive.

```bash
kubectl patch deployment lounge --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/env/0/valueFrom/configMapKeyRef/key","value":"GREETING"}]'
```

**Fault 2.** The new Pod starts and stops again after a few seconds:

```text
{"level":"INFO","msg":"listening","address":":8080","version":"v1"}
{"level":"INFO","msg":"asked to stop, finishing open requests"}
{"level":"INFO","msg":"stopped cleanly"}
```

Exit code 0 is not a crash. The kubelet stopped it, because the liveness probe failed. It asks
`/readyz`, and the app needs 15 seconds until it is ready, while the probe gives up after about six. The
Pod is stopped before it can finish starting, every time. Liveness must ask "are you alive?", not "are
you ready?" (lesson 07).

```bash
kubectl patch deployment lounge --type=json \
  -p '[{"op":"replace","path":"/spec/template/spec/containers/0/livenessProbe/httpGet/path","value":"/healthz"}]'
kubectl rollout status deployment/lounge
kubectl get endpointslices -l kubernetes.io/service-name=lounge
```

**Fault 3.** Now the Pod is `1/1`, and customers still get `Connection refused`. The EndpointSlice has
an address and no port:

```text
NAME           ADDRESSTYPE   PORTS     ENDPOINTS     AGE
lounge-dxff6   IPv4          <unset>   10.244.1.30   4m7s
```

The Service sends traffic to a port named `web`, and the container calls its port `http`. A name that
matches nothing is not an error, only an empty list.

```bash
kubectl patch service lounge --type=json -p '[{"op":"replace","path":"/spec/ports/0/targetPort","value":"http"}]'
sleep 3
kubectl exec tools -- wget -qO- -T 3 http://lounge/
```

</details>

## The story so far

The booking service has not changed in this lesson, but you have. When something breaks you now have an
order of questions, and you know which command answers each. Many of the faults were typing errors in
copied files. Lesson 19 reduces the copying.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Roll back first | Customers are served again quickly | The cause may be harder to find afterwards |
| Investigate first | You see the fault alive | The outage lasts longer |
| Images without a shell | A smaller target for attackers | You need `kubectl debug` |

## Check yourself

**1. A Deployment shows `0/1`, and `kubectl get pods` prints nothing. Where do you look?**

<details>
<summary>Answer</summary>

At the ReplicaSet's events, with `kubectl events` or `kubectl describe replicaset`. The Pod was refused
before it existed: a missing ServiceAccount, a quota, a security rule or an admission webhook.

</details>

**2. A container was stopped with exit code 137. Which two very different explanations are there, and
how do you tell them apart?**

<details>
<summary>Answer</summary>

It went over its memory limit, or it was asked to stop, did not do so in time and was killed. The
`Reason` next to the code says `OOMKilled` in the first case and `Error` in the second. The events show
whether a liveness probe had asked for the stop.

</details>

**3. `kubectl get endpointslices` lists an address, yet customers get "connection refused". Name two
possible causes.**

<details>
<summary>Answer</summary>

The address is listed but not ready, because the default output does not show that. Or the port is
wrong: the Service sends traffic to a port on which the app does not listen.

</details>

**4. `kubectl logs --previous` gives an error, although the Pod has restarted four times. What now?**

<details>
<summary>Answer</summary>

Try without `--previous`. While the container waits for its next start, the crashed one is still the
current one, so its log is in the ordinary place.

</details>

**5. All Pods are `1/1 Running`, and some customers have no answer. Which part of that picture may be
old news?**

<details>
<summary>Answer</summary>

The Pod status. If a node stops reporting, its Pods keep their last status for about five minutes. Check
`kubectl get nodes` as well.

</details>

## Key points

- Ask what changed. Then walk along the chain and stop at the first broken link.
- Collect evidence before you act, and change one thing at a time.
- `STATUS` is a snapshot. `RESTARTS`, exit codes and events tell the story.
- The same symptom can have many causes. The EndpointSlice separates "not ready", "not found" and "wrong
  port".
- A silent node keeps showing healthy Pods for minutes.
- If a release caused it, roll back first. Always fix the file at the end.

## Clean up

```bash
cd ../..
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-18
```

To check everything in this lesson automatically: `bash lessons/18-troubleshooting/verify.sh`. It breaks
and repairs every case, and stops the kubelet of one worker for about a minute, so do not run it while
you use the cluster for something else.

## Read more

- [Troubleshooting applications](https://kubernetes.io/docs/tasks/debug/debug-application/)
- [Debug running Pods](https://kubernetes.io/docs/tasks/debug/debug-application/debug-running-pod/),
  including `kubectl debug`
- [Debug Services](https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/)
- [How Pods handle problems with containers](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#container-restarts)
- [Troubleshooting clusters](https://kubernetes.io/docs/tasks/debug/debug-cluster/)
