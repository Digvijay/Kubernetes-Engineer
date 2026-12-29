# 04. Deployments: keep it running, change it safely

[Previous: Pods](../03-pods/README.md) | [Course home](../../README.md) | [Next: Services and DNS](../05-services-dns/README.md)

**Time:** 60 to 75 minutes | **Runs on:** the course cluster | **You need:** lesson 03

**After this lesson you can** keep several copies of an app running, replace a version without your
users noticing, recognise a release that is stuck, get back to the previous version, and explain why
a "zero downtime" update can still drop requests.

## In plain words

Imagine asking a florist to keep three fresh vases on your reception desk. You do not phone every
time a flower wilts. You placed a standing order: *three vases, fresh, always*. If someone knocks one
over, the florist notices there are only two and brings another. When you decide on tulips instead of
roses, they swap the vases one at a time, so the desk is never empty.

A **Deployment** is that standing order for a program. You say what should be running and how many
copies. Kubernetes keeps comparing your order with reality and fixes the difference, whether a copy
crashed, a machine died, or you asked for a new version.

That changes how you work. You stop giving instructions ("start this, stop that") and start
describing a result. The rest of this lesson is about what Kubernetes does to reach that result, and
where it needs your help to get it right.

## Words you will meet

| Word | Meaning |
|---|---|
| Deployment | A description of an app: which image, how many copies, how to replace them |
| Replica | One running copy of the app, in its own Pod |
| ReplicaSet | The object that keeps a fixed number of identical Pods alive; a Deployment makes one per version |
| Rollout | The process of moving from one version to the next |
| Label and selector | A tag on an object, and the rule that finds objects by tag |
| Readiness probe | A regular question to a Pod: can you take requests now? |
| Desired state | What you asked for, as opposed to what is currently running |

## The problem

In lesson 03 you started a Pod by hand. Here is what happens when a Pod like that is deleted, which is
also what you are left with when its machine fails:

```text
pod "lonely" deleted from lesson-04 namespace
Error from server (NotFound): pods "lonely" not found
```

It is gone, and nothing brings it back. Now picture the ferry company's booking service running that
way. One lost machine and nobody can book. And every new version means stopping the old Pod before
starting the next, so each release is an outage.

## How it works

You write the standing order as a file. This is the core of
[manifests/booking.yaml](manifests/booking.yaml):

```yaml
apiVersion: apps/v1
kind: Deployment
metadata:
  name: booking
spec:
  replicas: 3                  # how many copies
  selector:
    matchLabels:
      app: booking             # which Pods belong to this Deployment
  template:                    # the Pod to make copies of
    metadata:
      labels:
        app: booking           # must match the selector above
    spec:
      containers:
        - name: booking
          image: ferry/booking:v1
```

Everything under `template` is a Pod description, exactly like the ones in lesson 03. The Deployment
adds three things around it: a count, a way to recognise its Pods, and a plan for replacing them.

Apply it and look at what appeared:

```bash
kubectl create namespace lesson-04
kubectl config set-context --current --namespace lesson-04
kubectl apply -f lessons/04-deployments/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl get deployment,replicaset,pod
```

```text
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/booking   3/3     3            3           1s

NAME                                 DESIRED   CURRENT   READY   AGE
replicaset.apps/booking-55b7d76f4f   3         3         3       1s

NAME                           READY   STATUS    RESTARTS   AGE
pod/booking-55b7d76f4f-p82ql   1/1     Running   0          1s
pod/booking-55b7d76f4f-rhp86   1/1     Running   0          1s
pod/booking-55b7d76f4f-trjhj   1/1     Running   0          1s
```

You created one object and got five. The names show the chain: the Deployment made a **ReplicaSet**
called `booking-55b7d76f4f` (your names will differ), and that ReplicaSet made three Pods whose names begin with its own. The
middle part is a fingerprint of the Pod template. Change the template and you get a different
fingerprint, so a different ReplicaSet. That one detail is what makes updates and rollbacks possible.

## It repairs itself

Delete a Pod and look one second later:

```bash
kubectl delete "$(kubectl get pod -l app=booking -o name | head -1)" --wait=false
sleep 1
kubectl get pods
```

```text
NAME                       READY   STATUS        RESTARTS   AGE
booking-55b7d76f4f-g7tqd   1/1     Running       0          1s
booking-55b7d76f4f-p82ql   1/1     Terminating   0          2s
booking-55b7d76f4f-rhp86   1/1     Running       0          2s
booking-55b7d76f4f-trjhj   1/1     Running       0          2s
```

`g7tqd` was running before the deleted Pod had finished stopping. Nobody restarted anything. The
ReplicaSet counted two healthy Pods, compared that with three, and created one.

This compare-and-correct cycle is called **reconciliation**, and nearly everything in Kubernetes works
this way. Note what it does not do: the replacement is a **new** Pod with a new name and address, and
anything the old one kept in memory is lost (lesson 09).

### The count follows labels, not history

How does the ReplicaSet know which Pods are its own? By label. Change the label on a running Pod and
watch what happens:

```bash
pod=$(kubectl get pod -l app=booking -o name | head -1)
kubectl label "$pod" app=quarantine --overwrite
kubectl get pods -L app
```

```text
NAME                       READY   STATUS    AGE   APP
booking-5f796959f4-76fvg   1/1     Running   11s   quarantine
booking-5f796959f4-bk7lz   1/1     Running   2s    booking
booking-5f796959f4-dvwrd   1/1     Running   12s   booking
booking-5f796959f4-wmxjj   1/1     Running   12s   booking
```

The relabelled Pod keeps running but no longer counts, so a replacement appeared. This is a useful
trick: a misbehaving Pod can be taken out of service and kept alive for inspection. It is now yours to
remove, because no ReplicaSet looks after it: `kubectl delete "$pod"`. It is now yours to
remove, because no ReplicaSet looks after it: `kubectl delete "$pod"`.

## Changing the version

Change the image and Kubernetes performs a **rolling update**:

![A rolling update: change the image, a new ReplicaSet appears, it starts one new Pod, and the readiness probe decides. If ready, one old Pod is swapped out and the cycle repeats. If never ready, the rollout stops and the old Pods keep serving.](images/rolling-update.png)

Two settings decide the pace:

| Setting | Meaning | Default | In our file |
|---|---|---|---|
| `maxSurge` | How many Pods above the count may exist during the update | 25%, rounded up | 1 |
| `maxUnavailable` | How many Pods below the count are acceptable | 25%, rounded down | 0 |

With three replicas the defaults work out to the same 1 and 0. Writing them down makes the promise
visible: never fewer than three.

```bash
kubectl set image deployment/booking booking=ferry/booking:v2
kubectl rollout status deployment/booking
kubectl get replicaset
```

```text
NAME                 DESIRED   CURRENT   READY   AGE
booking-55b7d76f4f   0         0         0       28s
booking-6f578f9574   3         3         3       19s
```

The old ReplicaSet is still there, scaled to zero. It is the way back.

### Ready is your word, not a guess

Step 4 in the picture depends on a **readiness probe**. Our file has one, on the container:

```yaml
readinessProbe:
  httpGet:
    path: /readyz              # the app answers 200 here when it can work
    port: 8080
  periodSeconds: 2
```

Kubernetes asks the Pod `GET /readyz` every two seconds and sends it no traffic until it answers with
success. Without a probe, "the process has started" counts as ready.

To see the difference we removed the probe and made the app take eight seconds to start:

```text
deployment "booking" successfully rolled out

NAME                       READY   STATUS        AGE
booking-5f796959f4-76fvg   1/1     Running       1s
booking-5f796959f4-dvwrd   1/1     Running       2s
booking-5f796959f4-wmxjj   1/1     Running       2s
booking-8588dfb8b8-fzdm5   1/1     Terminating   24s
booking-8588dfb8b8-mdm6z   1/1     Terminating   24s
booking-8588dfb8b8-r45l9   1/1     Terminating   25s
```

Success after two seconds, every column green, and at that moment **every new Pod answered "not
ready"** while all the old ones were being shut down. The rollout was happy because nobody told it
what ready means. Lesson 07 covers probes in depth.

## The requests that still went missing

With three Pods always available and a readiness probe in place, an update should lose nothing. We
measured it: one client sending requests without a pause while the Deployment was updated three times.

| Setup | Run 1 | Run 2 | Run 3 |
|---|---|---|---|
| Readiness probe only | 36 failed of 4,625 | 12 of 6,100 | 12 of 6,038 |
| Plus a five second pause before stopping | 0 of 7,080 | 0 of 7,067 | 0 of 6,988 |

The errors were `Connection refused` and `download timed out`. The new Pods were fine. The problem was
the old ones.

When a Pod is told to stop, two things start **at the same time**: the app receives the signal to shut
down, and every machine in the cluster is told to stop sending it traffic. The second takes a moment to
arrive everywhere. Our app shuts down properly and quickly, so for a short while requests were still
being sent to a Pod that had already closed its door.

The fix is to wait before shutting down, so the traffic stops first:

```yaml
lifecycle:
  preStop:
    sleep:
      seconds: 5
```

Reproduce it yourself, with and without that block:

```bash
bash lessons/04-deployments/traffic-test.sh lesson-04
```

Your counts will differ. The pause must fit inside `terminationGracePeriodSeconds` (30 by default)
together with the time your app needs to finish its open requests.

## When a release goes wrong

Ask for an image that does not exist:

```bash
kubectl set image deployment/booking booking=ferry/booking:v3
sleep 25
kubectl get pods
kubectl get deployment booking
```

```text
NAME                       READY   STATUS             AGE
booking-66968ffc87-hd58w   0/1     ImagePullBackOff   25s
booking-6f578f9574-7m2vt   1/1     Running            42s
booking-6f578f9574-l82sv   1/1     Running            43s
booking-6f578f9574-w69ml   1/1     Running            44s

NAME      READY   UP-TO-DATE   AVAILABLE   AGE
booking   3/3     1            3           53s
```

This is the design working. One new Pod was tried, it never became ready, and the rollout went no
further. Three old Pods still serve every customer.

Look closely at the second table, because it catches people out: **`READY 3/3` does not mean the
release worked.** `UP-TO-DATE 1` is the column that shows it did not. In scripts, use
`kubectl rollout status`, which fails with a non-zero exit code when the rollout does not finish. Give
it a `--timeout`: by default Kubernetes waits ten minutes (`progressDeadlineSeconds`) before it reports
that a rollout is stuck, and it does not roll back by itself.

### Getting back

`kubectl rollout undo deployment/booking` returns to the previous ReplicaSet in seconds. It also prints
this, which is worth reading:

```text
Warning: resource deployments/booking was previously managed with 'kubectl apply'. Rolling back will
not update the kubectl.kubernetes.io/last-applied-configuration annotation, which may cause
unexpected behavior on future 'kubectl apply' operations. Consider using 'kubectl apply' with your
previous configuration file instead.
```

The cluster is back on the previous version, and your file knows nothing about it. Here the broken image
came from a command. In practice it usually comes from the file, and then the next `kubectl apply` brings
the failure back. So use `undo` to stop the damage, then fix the file, or better,
apply the previous file from Git in the first place. Lesson 20 automates that.

## Design guidance

- **Always set a readiness probe.** Without one, a rollout protects nobody.
- **Pin the image version.** With a moving tag such as `latest`, a restarted Pod may run different code
  from its neighbours, and there is no previous version to return to.
- **Run at least two replicas** for anything people depend on, and spread them (lesson 12).
- **Plan for two versions at once.** During an update both serve traffic. A new version that changes a
  database column in a way the old one cannot read will break the old Pods.
- **Pause before stopping** when an app receives traffic through a Service.
- **Choose labels once.** The selector cannot be changed later (`field is immutable`), so do not put a
  version number in it.

### When a rolling update is the wrong choice

If two versions must never run together, use `strategy: type: Recreate`. All old Pods stop before the new
ones start. You accept a short outage in exchange for never mixing versions. If you need to try a release
on a small share of users first, a plain Deployment cannot split traffic by percentage; lesson 11 shows
how a Gateway can.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `READY 3/3`, but the old version still answers | The rollout is stuck; old Pods are covering for it | Check `UP-TO-DATE` and `kubectl rollout status` |
| `ImagePullBackOff` | Wrong name or tag, or no permission to pull | `kubectl describe pod`, read the last events |
| Rollout never finishes, Pods are `Running` but `0/1` | The readiness probe fails | Compare the probe's path and port with the app |
| Errors for a few seconds during each release | Pods stop before traffic stops reaching them | Add a `preStop` pause and shut down gracefully |
| The rollback disappears after the next deployment | `undo` changed the cluster, not your file | Roll back by applying the previous file |
| `selector does not match template labels` | The two label blocks differ | Make them identical |

## Break it, then fix it

Apply the exercise file over the working one:

```bash
kubectl apply -f lessons/04-deployments/manifests/booking.yaml
kubectl apply -f lessons/04-deployments/manifests/broken.yaml
kubectl rollout status deployment/booking --timeout=20s
```

The rollout does not finish, yet the image exists and the new Pod is `Running`. Find the cause using only
`kubectl get`, `kubectl describe` and the events. Then fix it.

<details>
<summary>Hint</summary>

`Running` and ready are different things. Look at the `READY` column, then at the last events in
`kubectl describe pod` for the new Pod.

</details>

<details>
<summary>Solution</summary>

The readiness probe asks for `/ready`, and the app answers on `/readyz`, so every check gets a 404 and
the Pod never becomes ready. The old Pods keep serving, which is why nobody complained. Correct the path
and apply again, or apply `booking.yaml` to go back.

</details>

## The story so far

The booking service now survives a lost Pod and can be updated in front of its users. Its Pods still get
a new address each time they are replaced, and nothing outside the cluster can reach them. Lesson 05
gives the service a stable name.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| More replicas | Survives failures, more capacity | More CPU and memory reserved |
| `maxUnavailable: 0` | Full capacity during updates | Room for an extra Pod, slower rollouts |
| Higher `maxSurge` | Faster rollouts | More spare capacity needed |
| `preStop` pause | No dropped requests | Each Pod takes longer to stop |
| `Recreate` | Versions never mix | An outage on every release |

A Deployment treats its Pods as interchangeable. When each copy needs its own identity or its own disk,
as a database does, use a StatefulSet (lesson 09). For work that ends, use a Job (lesson 10).

## Check yourself

**1. You create one Deployment. Why do three kinds of object appear?**

<details>
<summary>Answer</summary>

The Deployment manages versions, and creates one ReplicaSet per version. The ReplicaSet manages the
count, and creates the Pods. Splitting the work this way lets an old version stay available at zero
copies, ready for a rollback.

</details>

**2. A teammate says the release succeeded because `kubectl get deployment` shows `READY 3/3`. What do you check?**

<details>
<summary>Answer</summary>

`UP-TO-DATE`, or `kubectl rollout status`. Old Pods count as ready too, so `3/3` can mean that the new
version never started and the previous one is still serving.

</details>

**3. Requests fail for a moment on every release, although three Pods are always available. Why?**

<details>
<summary>Answer</summary>

A stopping Pod is told to shut down at the same time as the cluster is told to stop sending it traffic.
The second takes a little longer to reach every machine, so some requests go to a Pod that has already
closed. A short `preStop` pause lets the traffic stop first.

</details>

**4. You run `kubectl rollout undo` and everything recovers. What is left to do?**

<details>
<summary>Answer</summary>

Check the file. If it still describes the broken version, the next `kubectl apply`, by you or by an
automated pipeline, brings the problem back.

</details>

**5. You remove the readiness probe and rollouts become much faster. Is that good?**

<details>
<summary>Answer</summary>

No. Kubernetes now treats a started process as ready. In our test the rollout reported success after two
seconds while none of the new Pods could serve and the old ones were already stopping.

</details>

**6. You change a running Pod's `app` label. What happens, and when is it useful?**

<details>
<summary>Answer</summary>

It no longer matches the selector, so the ReplicaSet stops counting it and creates a replacement, and the
Service stops sending it traffic. The Pod keeps running, which lets you examine a faulty one without
affecting users.

</details>

## Key points

- Describe the result you want. Kubernetes keeps correcting reality towards it.
- A Deployment makes one ReplicaSet per version, and each ReplicaSet makes the Pods.
- A readiness probe is what makes a rolling update safe.
- A stuck rollout protects users, but `READY 3/3` hides it. Check `UP-TO-DATE`.
- Pause before stopping, or updates drop requests.
- Roll back the file, not only the cluster.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-04
```

To check everything in this lesson automatically: `bash lessons/04-deployments/verify.sh`

## Read more

- [Deployments](https://kubernetes.io/docs/concepts/workloads/controllers/deployment/)
- [Pod termination](https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/#pod-termination)
- [Container lifecycle hooks](https://kubernetes.io/docs/concepts/containers/container-lifecycle-hooks/)
