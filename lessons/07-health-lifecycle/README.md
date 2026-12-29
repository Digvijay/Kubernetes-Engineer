# 07. Health and lifecycle: starting, serving and stopping well

[Previous: ConfigMaps and Secrets](../06-config-secrets/README.md) | [Course home](../../README.md) | [Next: Resources](../08-resources/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 to 06

**After this lesson you can** choose the right health check for each question, predict what Kubernetes does
when a check fails, recognise a check that makes a busy day worse, and give an app enough time to finish its
work before it stops.

## In plain words

Picture a launderette with ten washing machines and one attendant.

Some machines need a few minutes to warm up in the morning. The attendant waits and does not complain. When
a machine's filter is full, he hangs a sign on it: *do not use for now*. Customers go to the next machine,
and nobody touches the one with the sign, because it will be fine in a moment. Only when a machine is stuck,
with the drum still and the buttons dead, does he pull the plug and push it in again. That often works. But
whatever was in the drum has to be washed again.

Now think of a busy Saturday. All ten machines are running, and they react slowly. An impatient attendant
presses a button, sees nothing for one second, decides the machine is stuck and pulls the plug. The laundry
moves to the other nine, which become slower still. So he pulls the next plug.

Kubernetes is that attendant. You write his instructions: when to wait, when to hang up the sign, and when to
pull the plug. This lesson is about giving instructions that are still right on a Saturday.

## Words you will meet

| Word | Meaning |
|---|---|
| Probe | A question that the kubelet, the agent on each machine, asks a container at regular intervals |
| Startup probe | Has the app finished starting? The other probes wait until it has |
| Readiness probe | Can this Pod take requests now? |
| Liveness probe | Is this container beyond help, so that only a restart can fix it? |
| Signal | A short message from the operating system to a process, such as "please stop" |
| SIGTERM and SIGKILL | The polite request to stop, and the kill that cannot be refused |
| Grace period | The time between the two |
| `preStop` hook | Something that happens before the polite request is sent |
| gRPC | A way for programs to call each other, with its own standard for health checks |

## The problem

Kubernetes sees whether a process is running. It cannot see whether the process is any use. Three
situations look exactly the same from outside, and each needs a different response:

| Situation | Right response |
|---|---|
| The app is still loading its data | Wait |
| The app is healthy, but cannot take requests at this moment | Send requests elsewhere, and leave it alone |
| The app is stuck and will never recover | Restart it |

If you mix them up, you get either a broken Pod that nobody repairs, or a healthy one that is killed again
and again.

## How it works

![Three probes ask three questions. Startup: has it finished starting? If this fails too often, the container is restarted. Readiness: can it take requests now? If this fails, the Pod gets no traffic and is not restarted. Liveness: is it beyond help? If this fails, the container is restarted.](images/probes.png)

Our app needs ten seconds to start in this lesson. This is from [manifests/booking.yaml](manifests/booking.yaml):

```yaml
startupProbe:                     # has it finished starting? Up to 60 seconds
  httpGet:
    path: /readyz
    port: 8080
  periodSeconds: 2
  failureThreshold: 30
readinessProbe:                   # can it take requests now?
  httpGet:
    path: /readyz
    port: 8080
  periodSeconds: 2
  failureThreshold: 2
livenessProbe:                    # is it beyond help?
  httpGet:
    path: /healthz
    port: 8080
  periodSeconds: 5
  timeoutSeconds: 3
  failureThreshold: 3
```

Every probe has the same few settings. The kubelet asks every `periodSeconds` (default 10), waits at most
`timeoutSeconds` for an answer (default 1), and acts after `failureThreshold` failures in a row (default 3).
For HTTP, any status from 200 to 399 is a pass.

Notice the two addresses. `/readyz` answers "can I serve?" and may say no. `/healthz` answers only "am I still
able to answer at all?". That difference is the heart of this lesson.

```bash
kubectl create namespace lesson-07
kubectl config set-context --current --namespace lesson-07
kubectl apply -f lessons/07-health-lifecycle/manifests/client.yaml
kubectl apply -f lessons/07-health-lifecycle/manifests/booking.yaml
kubectl rollout status deployment/booking
```

For the first ten seconds every Pod is `0/1 Running`, and then it becomes `1/1`. No restarts, because the
liveness probe does not begin until the startup probe has passed.

### When readiness fails

The app has a switch for this lesson. `client` is a small Pod with a shell, from which we can call one
particular booking Pod by its address:

```bash
POD=$(kubectl get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
IP=$(kubectl get pod $POD -o jsonpath='{.status.podIP}')
kubectl exec client -- wget -qO- --post-data= "http://$IP:8080/admin/ready?value=false"
sleep 6; kubectl get pods -l app=booking
```

```text
NAME                       READY   STATUS    RESTARTS   AGE
booking-7b599f56f6-db86d   0/1     Running   0          19s
booking-7b599f56f6-jb9mj   1/1     Running   0          19s
booking-7b599f56f6-n2zcv   1/1     Running   0          19s
```

Two failed checks, two seconds apart, and the Pod is no longer ready. The list of addresses
behind the Service (lesson 05) shows the effect:

```bash
kubectl get endpointslice -l kubernetes.io/service-name=booking \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]} ready={.conditions.ready} serving={.conditions.serving}{"\n"}{end}'
kubectl exec client -- sh -c 'for i in $(seq 1 30); do wget -qO- http://booking/; done' |
  grep -o '"pod":"[^"]*"' | sort | uniq -c
```

```text
10.244.2.17 ready=true serving=true
10.244.1.12 ready=false serving=false
10.244.2.18 ready=true serving=true
     14 "pod":"booking-7b599f56f6-jb9mj"
     16 "pod":"booking-7b599f56f6-n2zcv"
```

All thirty requests to the Service went to the other two Pods, and none failed. The container was **not**
restarted. Let the app say yes again:

```bash
kubectl exec client -- wget -qO- --post-data= "http://$IP:8080/admin/ready?value=true"
sleep 6; kubectl get pods -l app=booking
```

All three are `1/1` again. The Pod went back into service with everything it held in memory intact.

### When liveness fails

Next, make a booking on that Pod, and then make its liveness checks hang, as they would in a program whose
threads all wait for each other:

```bash
kubectl exec client -- wget -qO- --post-data= "http://$IP:8080/bookings?name=Ana"
kubectl exec client -- wget -qO- --post-data= "http://$IP:8080/admin/hang"
sleep 40; kubectl get pods -l app=booking
kubectl describe pod $POD | grep -E 'Liveness probe failed|Killing'
kubectl exec client -- wget -qO- "http://$IP:8080/bookings"
```

```text
NAME                       READY   STATUS    RESTARTS      AGE
booking-7b599f56f6-db86d   1/1     Running   1 (19s ago)   67s
booking-7b599f56f6-jb9mj   1/1     Running   0             67s
booking-7b599f56f6-n2zcv   1/1     Running   0             67s
```

The container was restarted 21 seconds after the hang, and needed ten more to become ready. The events tell the story:

```text
Warning  Unhealthy  Liveness probe failed: Get "http://10.244.1.12:8080/healthz": context deadline
                    exceeded (Client.Timeout exceeded while awaiting headers)
Normal   Killing    Container booking failed liveness probe, will be restarted
```

The Pod kept its name and its address. The container inside it is new, and Ana's booking is gone: the list on
that Pod is now `[]`. A restart is a cure with a price.

There is a trap here for anyone who looks at it afterwards:

```bash
kubectl describe pod $POD | grep -A2 'Last State'
```

```text
Last State:     Terminated
  Reason:       Completed
  Exit Code:    0
```

`Completed`, exit code 0: it looks as though the app decided to leave. The kubelet asked politely first, our
app obeyed, and an app that obeys exits with success. **A restart with exit code 0 often means that a probe
did it.** The proof is in the events, and they are kept for only an hour by default.

## The app that could never start

Before startup probes existed, a slow start and a liveness probe were a bad combination. They still are, if you
forget the startup probe. [manifests/impatient.yaml](manifests/impatient.yaml) needs 30 seconds to start, and
its liveness probe gives up after three failures, five seconds apart, on `/readyz`:

```bash
kubectl apply -f lessons/07-health-lifecycle/manifests/impatient.yaml
sleep 40; kubectl get pod impatient
kubectl logs impatient --previous || kubectl logs impatient
```

```text
NAME        READY   STATUS    RESTARTS     AGE
impatient   1/1     Running   2 (9s ago)   40s
```

```text
{"msg":"listening", ...}
{"msg":"asked to stop, finishing open requests", ...}
{"msg":"stopped cleanly", ...}
```

`--previous` shows the attempt before the current one. If it is not available, the command falls back to the plain log.

The container is restarted halfway through every start, for ever. The log never shows an error, only an app that begins
and is told to stop. The `READY 1/1` is no comfort either: this Pod has no readiness probe, so it counts as
ready whenever its process runs.

People often fix this with a large `initialDelaySeconds`. That is a guess which every start must wait for, fast
or slow. A startup probe allows a long time (`periodSeconds` times `failureThreshold`, 60 seconds in our file)
and ends the moment the app is up.

## Something that surprises: the check that made the outage

Now the busy Saturday. [manifests/busy.yaml](manifests/busy.yaml) runs three copies with very little CPU, a
tenth of a core each, and a liveness probe with common-looking settings: one second to answer, two failures, and
restart. We sent the same heavy load from 200 clients for one minute, once with that liveness probe and once
without it. Nothing else changed.

```bash
bash lessons/07-health-lifecycle/overload-test.sh lesson-07
```

| Setup | Run 1 | Run 2 | Run 3 | Restarts |
|---|---|---|---|---|
| With the liveness probe: answered | 2,144 | 3,123 | 2,158 | 6, 4 and 7 |
| With the liveness probe: **failed** | **1,492** | **670** | **2,099** | |
| Without it: answered | 3,002 | 3,178 | 3,774 | none |
| Without it: **failed** | **297** | **68** | **36** | |

Your numbers will differ with the speed of your machine.

The app was never broken. It was slow, because it was busy, and a slow answer to `/healthz` counted as a dead
one. Every restart then took a working copy away for more than ten seconds, and pushed its share onto the
others.

![A spiral in five steps. 1: heavy load arrives. 2: answers become slow. 3: the liveness check times out. 4: the kubelet restarts a healthy container. 5: the remaining Pods receive its share of the load, become slower still, and the cycle repeats from step 2.](images/restart-spiral.png)

The probe turned "slow" into "down". The same thing happens when `/healthz` checks the database: the database
has a bad minute, every copy fails its liveness check at the same moment, and Kubernetes restarts all of them.
When the database returns, nothing is running that could use it.

So a liveness probe must only fail for something that **a restart of this container would fix**. A slow
answer, a full queue or a missing database is not on that list. Those belong in the readiness probe, or in
no probe at all. If your app exits by itself when it is broken, you do not need a liveness probe: Kubernetes
restarts a container that exits anyway.

Readiness needs care too. If every copy reports "not ready" at the same moment because of a shared database,
the Service has nobody left to send requests to, and callers get a refused connection instead of a helpful
error page.

## Stopping well

Lesson 04 showed that a Pod needs a short pause before it stops, so that traffic ends first, and measured the
errors without it. That is one piece of a sequence. When a Pod is deleted, for whatever reason:

1. The Pod is marked as terminating. The grace period starts to run, 30 seconds by default. At the same time,
   Services begin to leave the Pod out.
2. The `preStop` hook runs, if there is one. The polite request waits until it has finished.
3. The main process receives its stop signal, normally SIGTERM.
4. The app should stop accepting new work, finish what it has begun, and exit.
5. If it is still there when the grace period ends, SIGKILL ends it at once.

The sentence people miss is in step 1: **the pause comes out of the same budget.**
[manifests/shutdown.yaml](manifests/shutdown.yaml) starts three Pods. Send each a request that takes nine seconds,
and delete the Pod after one:

```bash
kubectl apply -f lessons/07-health-lifecycle/manifests/shutdown.yaml
kubectl wait --for=condition=Ready pod/patient pod/hasty pod/squeezed
for name in patient hasty squeezed; do
  echo "== $name"
  ip=$(kubectl get pod $name -o jsonpath='{.status.podIP}')
  kubectl exec client -- wget -qO- -T 20 "http://$ip:8080/work?ms=9000" &
  sleep 1; time kubectl delete pod $name; wait
done
```

An answer looks like `{"pod":"patient","worked_ms":9000}`, a lost one like `wget: error getting response`. We also
recorded the exit codes:

| Pod | Grace period | `preStop` | The open request | Exit code | Pod gone after about |
|---|---|---|---|---|---|
| `patient` | 30 s | none | answered | 0 | 9 to 10 s |
| `hasty` | 2 s | none | **lost** | 137 | 3 s |
| `squeezed` | 5 s | 5 s pause | **lost** | 137 | 8 to 10 s |

`patient` was asked to stop, finished the request, and left. A long grace period costs nothing when the app
is quick: it is a maximum, not a waiting time. Exit code 137 is 128 plus 9, and 9 is the number of SIGKILL.

`squeezed` spent its whole grace period on the pause. Kubernetes grants two extra seconds in that case, which
was not enough. Its log ends in the middle of a sentence, so to speak:

```text
{"msg":"asked to stop, finishing open requests"}
```

There is no "stopped cleanly" after it. Hence the rule: grace period = pause + longest request + a margin. Our
`booking.yaml` uses 40: five for the pause, up to twenty for the app's own shutdown, and room to spare.

An app must also cooperate. It has to receive the signal, and that fails more often than you would expect. If
the container starts a shell script that starts your app, the shell gets the signal and may not pass it on. Use
`exec` in the script, or start the app directly.

### When the app expects another signal

Not every program treats SIGTERM as "finish and go". Some stop at once, or ignore it, and expect another signal for an
orderly end. An image can declare the signal it wants, but you may not control the image. Since v1.38
you can say it in the Pod (`ContainerStopSignals`, beta and on by default):

```yaml
spec:
  os:
    name: linux                 # required when stopSignal is set
  containers:
    - name: app
      lifecycle:
        stopSignal: SIGINT
```

[manifests/stop-signal.yaml](manifests/stop-signal.yaml) has two copies of a small script that only understands
SIGINT:

```bash
kubectl apply -f lessons/07-health-lifecycle/manifests/stop-signal.yaml
kubectl wait --for=condition=Ready pod/deaf pod/listening
kubectl get pod deaf listening \
  -o custom-columns='POD:.metadata.name,SIGNAL:.status.containerStatuses[0].stopSignal'
time kubectl delete pod deaf
time kubectl delete pod listening
```

```text
POD         SIGNAL
deaf        SIGTERM
listening   SIGINT
```

Deleting `deaf` took 12.9 seconds: the script ignored the signal, the grace period of ten seconds ran out, and
it was killed with 137. `listening` took 1.5 seconds, printed `closing the ledger` and exited with 0. Without
the `os` field, the API server refuses the Pod: `stopSignal: Forbidden: may not be set for containers with empty
spec.os.name`.

If deleting a Pod always takes exactly as long as its grace period, the app is not hearing you.

## Other ways to ask

HTTP is one of four kinds of probe:

| Kind | Passes when | Consider |
|---|---|---|
| `httpGet` | The status is 200 to 399 | The usual choice for web services |
| `tcpSocket` | The port accepts a connection | Says little: a stuck app often still accepts connections |
| `grpc` | The standard health service answers `SERVING` | For gRPC services, stable since v1.27 |
| `exec` | A command in the container exits with 0 | Starts a process every time, so use long periods |

A gRPC probe needs no helper program in the image:

```yaml
readinessProbe:
  grpc:
    port: 5000
```

[manifests/grpc.yaml](manifests/grpc.yaml) runs a small test server from the Kubernetes project. Tell it to
report that it is not serving. Readiness fails within seconds, and the liveness probe follows:

```bash
kubectl apply -f lessons/07-health-lifecycle/manifests/grpc.yaml
kubectl wait --for=condition=Ready pod/grpc --timeout=120s
IP=$(kubectl get pod grpc -o jsonpath='{.status.podIP}')
kubectl exec client -- wget -qO- "http://$IP:8080/make-not-serving"; echo
sleep 20; kubectl describe pod grpc | grep -E 'NOT_SERVING|Killing'
```

```text
Warning  Unhealthy  Readiness probe failed: service unhealthy (responded with "NOT_SERVING")
Warning  Unhealthy  Liveness probe failed: service unhealthy (responded with "NOT_SERVING")
Normal   Killing    Container server failed liveness probe, will be restarted
```

Two additions are beta in v1.38 and on by default: `mode: TLS` for gRPC servers that accept only encrypted
connections (the certificate is not verified), and `protocol: HTTP2` in `httpGet` for servers that speak only
unencrypted HTTP/2. Kubelets older than v1.38 ignore both fields by default, so upgrade the machines first.

## Design guidance

- **Start with readiness.** Every app behind a Service needs it. Add a startup probe when starting takes more
  than a few seconds.
- **Add a liveness probe only if you can name the fault it cures.** "The program can deadlock" is a good reason.
  "Everybody has one" is not.
- **Make liveness slow and forgiving.** Several seconds of timeout, several failures. It should be the last to
  react, well after readiness has already taken the Pod out of service.
- **Never check a dependency in liveness.** Your restart does not repair somebody else's database.
- **Keep the checks cheap.** They run all day on every copy.
- **Write down the shutdown sum** next to `terminationGracePeriodSeconds`, as our manifest does.

### When you need something else

Work that takes an hour cannot be saved by a grace period. Make it resumable, and run it as a Job (lesson 10). A
long-lived connection, such as a video call or a chat, needs a way to tell the client to reconnect. And if one
stuck request should not count against the whole copy, put a timeout on the request, inside the app.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Restarts with exit code 0, clean logs | A probe is restarting a healthy app | Read the events; look for `failed liveness probe` or `failed startup probe` |
| Restarts only at busy times | Liveness timeout too short, or too little CPU | Longer timeout, or remove the probe; check CPU (lesson 08) |
| All copies restart together | Liveness checks a shared dependency | Move that check to readiness |
| The app never finishes starting | No startup probe, or its budget is too small | `periodSeconds` times `failureThreshold` above the slowest start |
| Deleting a Pod always takes 30 seconds | The app does not receive or handle the signal | Start it directly or with `exec`; set `stopSignal` |
| Exit code 137 during releases | The grace period is shorter than pause plus work | Increase `terminationGracePeriodSeconds` |

Exit code 137 has a second common cause, a memory limit. Lesson 08 shows how to tell them apart.

## Break it, then fix it

```bash
kubectl apply -f lessons/07-health-lifecycle/manifests/broken.yaml
sleep 45; kubectl get pod never-ready
kubectl logs never-ready --previous || kubectl logs never-ready
```

```text
NAME          READY   STATUS             RESTARTS     AGE
never-ready   0/1     CrashLoopBackOff   3 (5s ago)   45s
```

You may also see `Running`. The Pod switches between the two: it runs for ten seconds, is stopped, and waits a little
longer each time. The last line covers both cases. While an attempt is running, the log you want is one step back, so
`--previous` finds it. While the Pod waits, `--previous` can fail with `unable to retrieve container logs`, and the plain
log shows the last attempt.

The Pod never becomes ready, and its log contains nothing but a polite goodbye. This file does have a
startup probe. Why does it not help?

<details>
<summary>Hint</summary>

Who asked the app to stop? The events name the probe. Then multiply two numbers in the file and compare the
result with a third.

</details>

<details>
<summary>Solution</summary>

The event says `Container booking failed startup probe, will be restarted`. The probe allows 2 seconds times 5
failures, so about 10 seconds, and the app needs 25 (`STARTUP_SECONDS`). Raise `failureThreshold` to 30. Take the
slowest start you have ever seen, not the usual one: starts are slower when a machine is busy, which is exactly
when Pods are being replaced.

A Pod's probes cannot be edited in place, so delete the Pod and create it again.

</details>

## The story so far

The booking service now says when it is ready, is restarted only when that helps, and finishes its open requests
before it leaves. In the overload test, however, each copy had only a tenth of a core, and we chose that number
without explaining it. Lesson 08 is about how much CPU and memory to ask for, and what happens when you are
wrong.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| A liveness probe | A stuck app recovers alone | A wrong one restarts healthy copies under load |
| A strict readiness probe | Traffic avoids a weak copy quickly | Copies leave and return often; all may leave at once |
| A generous startup budget | Slow starts survive | A truly broken start is noticed later |
| A long grace period | Work is finished | Moving Pods off a machine may take longer |
| A `preStop` pause | No lost requests at the start of shutdown | Uses part of the grace period |

## Check yourself

**1. The database is down for two minutes. Which probe should notice, and what should happen to the Pods?**

<details>
<summary>Answer</summary>

At most the readiness probe: the Pods stop receiving requests they cannot answer, and return when the database
does. Liveness must keep passing, because restarting the app does not repair the database.

</details>

**2. A container shows `Completed`, exit code 0 and five restarts. Did the app decide to exit?**

<details>
<summary>Answer</summary>

Probably not. An app that shuts down properly when a probe asks it to also exits with 0. Look for
`failed liveness probe` or `failed startup probe` in the events.

</details>

**3. The grace period is 30 seconds, the `preStop` pause is 25, and requests take up to 10. What happens?**

<details>
<summary>Answer</summary>

The pause uses 25 of the 30 seconds, so the app has five left. Longer requests are cut off, and the container
exits with 137. The grace period should be more than 35 seconds.

</details>

**4. Why not simply use `initialDelaySeconds: 60` instead of a startup probe?**

<details>
<summary>Answer</summary>

It is a fixed guess. On a good day it delays the first check by 60 seconds for nothing, and on a bad day the app
needs 70 and is killed. A startup probe ends when the app is up and can allow a much longer maximum.

</details>

**5. Under heavy load, removing the liveness probe reduced the errors. Why?**

<details>
<summary>Answer</summary>

The copies were slow, not stuck. The probe took a slow answer for a dead app and restarted it, which removed
capacity when it was needed most and gave the remaining copies more to do.

</details>

## Key points

- Startup: wait. Readiness: stop sending. Liveness: restart. Three questions, three responses.
- A liveness probe should fail only when a restart would help.
- A probe that is too strict turns a slow service into a broken one.
- Exit code 0 with restarts points to a probe. Exit code 137 means killed.
- Grace period = pause + longest request + a margin.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-07
```

To check everything in this lesson automatically: `bash lessons/07-health-lifecycle/verify.sh`

## Read more

- [Liveness, readiness and startup probes](https://kubernetes.io/docs/concepts/workloads/pods/probes/)
- [Termination of Pods](https://kubernetes.io/docs/concepts/workloads/pods/pod-termination/)
- [Container lifecycle hooks](https://kubernetes.io/docs/concepts/containers/container-lifecycle-hooks/)
