# 06. ConfigMaps and Secrets: settings that live outside the image

[Previous: Services and DNS](../05-services-dns/README.md) | [Course home](../../README.md) | [Next: Health and lifecycle](../07-health-lifecycle/README.md)

**Time:** 60 to 75 minutes | **Runs on:** the course cluster | **You need:** lessons 03 to 05

**After this lesson you can** give the same image different settings in different places, predict which
running Pods notice a changed setting and when, make a settings change as safe as a code change, and
explain exactly what a Kubernetes Secret does and does not protect.

## In plain words

You travel by train every day, and you carry a pocket timetable. It was correct on the day it was
printed. If the railway changes the 08:15 to 08:05, the card in your pocket does not know. You keep
arriving ten minutes late until you pick up a new card.

The station also has a board on the wall. When the timetable changes, a member of staff walks over and
replaces the sheet. Everyone who looks at the board gets the new times, although not at the very second
the decision was made: somebody has to do the round first.

Two passengers can now disagree about when the train leaves, and both are reading an official timetable.

Programs get their settings in the same two ways: a card handed over when they start, or a board they can
look at again. Most of the confusion about changing settings in Kubernetes comes from not knowing which
of the two an app is using. This lesson shows you how to tell, how long the staff take to reach the
board, and how to make sure that nobody travels with an old card.

## Words you will meet

| Word | Meaning |
|---|---|
| ConfigMap | An object that holds settings as names and values, outside any image |
| Secret | The same idea for sensitive values, with a few extra precautions |
| Environment variable | A named value handed to a program when it starts |
| Volume | A directory that Kubernetes places inside a container |
| kubelet | The Kubernetes agent on each machine, which starts containers and keeps them as described |
| etcd | The database where the cluster stores every object |
| base64 | A way to write any bytes as plain letters and digits. It has no key and hides nothing |
| Projected volume | One directory filled from several sources |

## The problem

The booking app greets its passengers. In winter the greeting should say that the winter timetable is in
force. The text could be built into the image, but then a changed sentence needs a new image, a new
version number and a new test run. The test environment would need an image of its own, and the thing you
tested would no longer be the thing you ship.

Passwords are worse. Anyone who can pull an image can read everything inside it.

So we want one image and, separately, the settings for each place it runs.

## How it works

A **ConfigMap** is a small object with names and values. This is the first part of
[manifests/booking.yaml](manifests/booking.yaml):

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: booking-config
data:
  GREETING: Welcome aboard
  routes.txt: |
    harbour - island
    island - lighthouse
```

A value can be one word or a whole file. Kubernetes does not interpret either. The Deployment in the same
file then hands one of the values to the app as an environment variable:

```yaml
env:
  - name: GREETING
    valueFrom:
      configMapKeyRef:
        name: booking-config
        key: GREETING
```

The Pod names the ConfigMap, never its contents. In the test environment, a ConfigMap with the same name
and other values gives the same Deployment a different greeting. Both objects must be in the same
namespace.

We also start a second Pod called `reader`. The booking image contains nothing but the app, not even a
shell, so `reader` is our window: it receives the same ConfigMap in three different ways, plus a Secret.

```bash
kubectl create namespace lesson-06
kubectl config set-context --current --namespace lesson-06
kubectl apply -f lessons/06-config-secrets/manifests/booking.yaml
kubectl apply -f lessons/06-config-secrets/manifests/reader.yaml
sleep 14; kubectl get pod reader
kubectl describe pod reader | tail -2
```

```text
NAME     READY   STATUS              RESTARTS   AGE
reader   0/1     ContainerCreating   0          14s
```

It does not start, and the last event says why:

```text
Warning  FailedMount  6s (x5 over 14s)  kubelet  MountVolume.SetUp failed for volume "payment" :
                                                 secret "payment" not found
```

This is deliberate. A Pod that refers to something missing waits for it, instead of starting with half its
settings. Create the Secret, and the Pod starts without any further help:

```bash
kubectl create secret generic payment --from-literal=token=demo-not-a-real-token
kubectl wait --for=condition=Ready pod/reader --timeout=180s
```

### Two ways in: a value or a file

| | Environment variable | Mounted file |
|---|---|---|
| The app reads it | Once, when it starts | Whenever it opens the file |
| Good for | Short values, apps that expect variables | Whole configuration files, certificates |
| Follows a change | No | Yes, after a delay |
| Easily leaked by | Crash reports, debug pages, child processes | A bug that serves files |

A mounted ConfigMap becomes a directory with one file per name:

```bash
kubectl exec reader -- ls -la /etc/booking
```

```text
drwxr-xr-x  2 root root 4096 ..2026_12_29_11_30_47.2208953153
lrwxrwxrwx  1 root root   32 ..data -> ..2026_12_29_11_30_47.2208953153
lrwxrwxrwx  1 root root   15 GREETING -> ..data/GREETING
lrwxrwxrwx  1 root root   17 routes.txt -> ..data/routes.txt
```

The files are links that pass through `..data`, which points to a directory with a date in its name. When
the ConfigMap changes, the kubelet writes a complete new directory and then moves that one link. An app
therefore sees all the old files or all the new ones, never a mixture.

## Which changes reach a running Pod?

![You change a ConfigMap. A mounted file follows by itself, 41 to 88 seconds later in our test. An environment variable changes only when the container starts again. A file mounted with subPath does not change in a running container. A ConfigMap with a new name starts a controlled rollout.](images/config-updates.png)

We will ask the app for its greeting several times. This small function sends thirty requests and counts the
answers. Define it in your terminal, then change the greeting and ask straight away:

```bash
ask() {
  kubectl exec reader -- sh -c 'for i in $(seq 1 30); do wget -qO- http://booking/; done' |
    grep -oE '"(greeting|pod)":"[^"]*"' | paste - - | sort | uniq -c
}
kubectl patch configmap booking-config --type merge \
  -p '{"data":{"GREETING":"Winter timetable in force"}}'
ask
```

```text
     11 "greeting":"Welcome aboard"    "pod":"booking-667d8db978-2rl54"
      7 "greeting":"Welcome aboard"    "pod":"booking-667d8db978-zlzcq"
     12 "greeting":"Welcome aboard"    "pod":"booking-667d8db978-znxh9"
```

Every answer still says `Welcome aboard`. The Pods hold a printed card. The file in `reader` does change,
so we measured how long that takes, by changing the value and reading the file until the new text
appeared:

| Attempt | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| Seconds until the file changed | 88 | 74 | 41 | 74 | 68 | 65 |

Nothing is wrong. The kubelet looks at each of its Pods again on a regular round, about once a minute by
default, and compares files with ConfigMaps on that round. How long you wait depends on where in the round
your change arrives. A change to the Pod object itself, however, gets attention at once. Adding a
harmless annotation is enough:

```bash
kubectl annotate pod reader refreshed="$(date +%s)" --overwrite
```

With that nudge, the same change took between 0.2 and 0.6 seconds in five attempts. It is handy when you
are testing. It is not a way to run production.

Two things to remember about files:

- **A file mounted with `subPath` stays as it is while the container runs.** `subPath` places a single
  file into an existing directory, and it bypasses the link described above. After eleven changes, ours
  still said `Welcome aboard`. It caught up only when the container was restarted.
- **A new file is not a new setting.** The app must read the file again. Many programs read their
  configuration once at the start, and for those a mounted file is just another printed card.

## Something that surprises: the change that arrives days later

The booking Pods still have the old greeting, and the ConfigMap has the new one. Delete one Pod, which is what
happens to a Pod whenever its machine is replaced:

```bash
kubectl delete pod $(kubectl get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
kubectl rollout status deployment/booking
ask
```

```text
      9 "greeting":"Welcome aboard"               "pod":"booking-667d8db978-zlzcq"
     12 "greeting":"Welcome aboard"               "pod":"booking-667d8db978-znxh9"
      9 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-cxdwh"
```

One Deployment, one version, two behaviours. A passenger who reloads the page gets either greeting. Next,
make one of the old Pods stop answering its health check, so that Kubernetes restarts the container inside
the same Pod (lesson 07 explains how that works):

```bash
IP=$(kubectl get pod -l app=booking --sort-by=.metadata.creationTimestamp -o jsonpath='{.items[0].status.podIP}')
kubectl exec reader -- wget -qO- --post-data= "http://$IP:8080/admin/hang"
sleep 25; kubectl get pods -l app=booking
ask
```

```text
NAME                       READY   STATUS    RESTARTS      AGE
booking-667d8db978-cxdwh   1/1     Running   0             33s
booking-667d8db978-zlzcq   1/1     Running   1 (12s ago)   53s
booking-667d8db978-znxh9   1/1     Running   0             53s

     10 "greeting":"Welcome aboard"               "pod":"booking-667d8db978-znxh9"
     10 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-cxdwh"
     10 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-zlzcq"
```

`zlzcq` came back saying `Winter timetable in force`. Environment variables are looked up every time a
container starts, not only when a Pod is created. A crash is enough to load the new settings.

The Deployment's history shows no trace of any of this:

```bash
kubectl rollout history deployment/booking
```

```text
REVISION  CHANGE-CAUSE
1         <none>
```

Now replace the greeting with a database address that contains a typing error. You change it on Monday and
nothing happens, so you assume it worked. On Thursday a machine is replaced and a third of the Pods fail.
Nobody connects the two events. **An edited ConfigMap is a release without a rollout:** no readiness
check, no gradual replacement, no history, and no fixed moment when it takes effect.

## Making a settings change a real release

A Deployment starts a rollout only when its Pod template changes (lesson 04). So the settings must leave a
mark in the template. There are two common ways.

**A checksum in an annotation.** Calculate a fingerprint of the ConfigMap and write it into the template:

```bash
sum=$(kubectl get configmap booking-config -o jsonpath='{.data}' | sha256sum | cut -c1-12)
kubectl patch deployment booking -p \
  "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"checksum/config\":\"$sum\"}}}}}"
kubectl rollout status deployment/booking
sleep 6; ask
```

All Pods now say `Winter timetable in force`. Different settings give a different fingerprint, a different template
and a normal rollout. Helm charts often do this (lesson 19).

Now go back to the previous version, the one that said `Welcome aboard`:

```bash
kubectl rollout undo deployment/booking
kubectl rollout status deployment/booking
sleep 6; ask
```

```text
     10 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-hpv5d"
     14 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-j7pqt"
      6 "greeting":"Winter timetable in force"    "pod":"booking-667d8db978-lmwhh"
```

Every Pod was replaced, and nothing changed. Keep that result in mind while you try the second way.

**A new name for every version.** Put a fingerprint in the name of the ConfigMap itself. `kubectl` has a
tool called Kustomize built in that does this for you. See
[manifests/hashed/kustomization.yaml](manifests/hashed/kustomization.yaml):

```yaml
configMapGenerator:
  - name: booking-config
    literals:
      - GREETING=Welcome aboard
generatorOptions:
  immutable: true
```

```bash
kubectl delete deployment/booking configmap/booking-config
kubectl apply -k lessons/06-config-secrets/manifests/hashed
kubectl rollout status deployment/booking
```

Edit the greeting in that file, here with `sed`, apply again, and list the ConfigMaps:

```bash
sed -i 's/Welcome aboard/Winter timetable in force/' \
  lessons/06-config-secrets/manifests/hashed/kustomization.yaml
kubectl apply -k lessons/06-config-secrets/manifests/hashed
kubectl rollout status deployment/booking
kubectl get configmaps
```

```text
NAME                        DATA   AGE
booking-config-88dtkf8kth   1      3s
booking-config-g5f85892hf   1      2s
kube-root-ca.crt            1      75s
```

The old ConfigMap is still there, and the Deployment now names the new one. (`kube-root-ca.crt` is in every namespace.
Kubernetes puts it there.)

### The difference shows when you go back

Both methods roll forward correctly. Now go back once more:

```bash
kubectl rollout undo deployment/booking
kubectl rollout status deployment/booking
sleep 6; ask
```

This time the old greeting returns. Side by side:

| Method | Greeting after the change | Greeting after `undo` |
|---|---|---|
| Checksum annotation | Winter timetable in force | **Winter timetable in force** |
| Hashed name | Winter timetable in force | Welcome aboard |

With a checksum, `undo` restores the old template with its old fingerprint, and replaces every Pod. But
there is only one ConfigMap, and it holds the new text. The rollback reports success and changes nothing.
With hashed names, the old template refers to the old ConfigMap, which still exists.

Hashed names have a cost: old ConfigMaps pile up until somebody removes them. Keep as many as you
keep old versions of the Deployment.

### Immutable settings

`immutable: true` (stable since v1.21) makes the API server refuse any change to the contents:

```bash
kubectl patch configmap booking-config-88dtkf8kth --type merge -p '{"data":{"GREETING":"Hello"}}'
```

```text
The ConfigMap "booking-config-88dtkf8kth" is invalid: data: Forbidden: field is immutable when
`immutable` is set
```

The switch cannot be turned off again either; you can only delete the object. That fits hashed names
well, because a changed value gets a new name anyway. There is a second benefit in large clusters: the
kubelets stop watching immutable objects, which takes load off the API server.

## Secrets: what they protect, and what they do not

A **Secret** looks like a ConfigMap for sensitive values. Read ours back:

```bash
kubectl get secret payment -o yaml
```

```yaml
apiVersion: v1
data:
  token: ZGVtby1ub3QtYS1yZWFsLXRva2Vu
kind: Secret
metadata:
  name: payment
  ...
type: Opaque
```

The token looks scrambled. It is only written in another alphabet, and anyone can read it back:

```bash
kubectl get secret payment -o jsonpath='{.data.token}' | base64 -d
```

```text
demo-not-a-real-token
```

No password was asked for, because none exists. **base64 is not encryption.** Kubernetes uses it so that a
value may contain any bytes, such as those of a certificate, inside a text file. Encryption needs a key.
base64 is closer to writing a door code in capital letters.

What does a Secret give you, then? Mostly a separate type, and that is worth more than it sounds:

- **Separate permission.** You can let a colleague read every ConfigMap and no Secret (lesson 14).
- **Less accidental display.** `kubectl describe secret payment` prints `token: 21 bytes`, not the value.
- **Memory instead of disk.** A mounted Secret lives in a `tmpfs`, a file system held in memory. The
  ConfigMap next to it was on the machine's disk:

```bash
kubectl exec reader -- mount | grep -E '/etc/(booking|payment)'
```

```text
/dev/sdd on /etc/booking type ext4  (ro,relatime,...)
tmpfs    on /etc/payment type tmpfs (ro,relatime,...,noswap)
```

- **Encryption in the cluster's database,** if somebody turns it on.

### Encryption at rest

By default a Secret is stored readably in etcd. On the course cluster you can look. (On a managed service
you cannot reach etcd, but the same question applies to it: is it encrypted, and with whose key?)

```bash
kubectl -n kube-system exec etcd-ferry-control-plane -- etcdctl \
  --cacert /etc/kubernetes/pki/etcd/ca.crt --cert /etc/kubernetes/pki/etcd/server.crt \
  --key /etc/kubernetes/pki/etcd/server.key \
  get /registry/secrets/lesson-06/payment | tr -c '[:print:]\n' '.'
```

```text
...
.token..demo-not-a-real-token..Opaque..".
```

Whoever holds a backup of etcd holds every password. **Encryption at rest** closes that gap: the API
server encrypts objects before it stores them. An administrator turns it on with a configuration file for
the API server. We did so on a spare cluster, and looked at the same Secret again:

| Step | What etcd holds for the Secret |
|---|---|
| Before | `k8s.....v1..Secret........payment....lesson-06` |
| Encryption turned on, Secret not touched | `k8s.....v1..Secret........payment....lesson-06` |
| Secret written again with `kubectl replace` | `k8s:enc:secretbox:v1:key1:.Q.....@O.n.>.a` |

The middle row is the trap. Encryption applies when an object is **written**, so existing Secrets stay
readable until each one is written again. Turning it on is half the job.

Then there is the key. If it sits in a file on the control plane machine, a stolen etcd backup is useless,
but a stolen machine is not. A key management service (KMS) keeps the key outside the cluster. The KMS v2
provider has been stable since v1.29, and cloud providers offer it as an option.

Neither changes what the API returns. `kubectl get secret` prints the value to anyone with permission, and
**anyone who may create a Pod in a namespace can read every Secret in it**, by mounting it. Encryption at
rest protects the storage. Permissions protect the rest.

### External secret stores

Many companies already keep passwords in a central vault, with audit records and automatic renewal. Two
patterns connect such a vault to Kubernetes:

| Pattern | How it works | Consequence |
|---|---|---|
| Copy into a Secret, for example with the External Secrets Operator | A program in the cluster reads the vault and maintains ordinary Secrets | Apps need no change; a copy lives in etcd |
| Mount directly, with the Secrets Store CSI Driver | The value is fetched when the Pod starts and appears as a file | No copy in etcd by default; Pods cannot start when the vault is unreachable |

Both need a way to prove to the vault who is asking, without keeping another password for that. The
answer is a short-lived identity token, which comes next.

## Several sources in one directory

A **projected volume** fills one directory from several places.
[manifests/projected.yaml](manifests/projected.yaml) combines four:

```yaml
volumes:
  - name: everything
    projected:
      sources:
        - configMap:
            name: booking-config
            items: [{key: routes.txt, path: routes.txt}]
        - secret:
            name: payment
            items: [{key: token, path: payment/token}]
        - downwardAPI:
            items: [{path: pod-name, fieldRef: {fieldPath: metadata.name}}]
        - serviceAccountToken:
            path: identity/token
            audience: payments.ferry.example
            expirationSeconds: 600
```

The hashed ConfigMap has no `routes.txt`, so apply `booking.yaml` first to get the original one back.

```bash
kubectl apply -f lessons/06-config-secrets/manifests/booking.yaml
kubectl apply -f lessons/06-config-secrets/manifests/projected.yaml
kubectl wait --for=condition=Ready pod/projected --timeout=60s
kubectl exec projected -- sh -c 'cd /etc/booking; ls; cat pod-name'
```

```text
identity
payment
pod-name
routes.txt
projected
```

`items` selects names and chooses paths, so an app receives only what it needs. The **downward API** gives
a Pod facts about itself, such as its own name.

The last source is the interesting one. A `serviceAccountToken` is a signed statement about who this Pod
is. Its middle part is readable text, once decoded:

```bash
kubectl exec projected -- cat /etc/booking/identity/token | cut -d. -f2 | tr '_-' '/+' | base64 -d; echo
```

```json
{"aud": ["payments.ferry.example"],
 "iat": 1798554595, "exp": 1798555195,
 "kubernetes.io": {"namespace": "lesson-06", "pod": {"name": "projected"}},
 "sub": "system:serviceaccount:lesson-06:default"}
```

(Trimmed.) It is valid for ten minutes (`exp` minus `iat` is 600), only for the receiver named in `aud`, and only
while this Pod exists. The kubelet replaces it before it expires. A payment service that trusts this
cluster can accept the token, and then there is no password to store, leak or renew. Lessons 14 and 24
build on this. (`base64` may complain about `invalid input` at the end: tokens leave out the usual padding.)

## Design guidance

- **One image, many settings.** If two environments need two images, something belongs in a ConfigMap.
- **Treat settings as a release.** Use hashed names or a checksum, so that a bad value is stopped by the
  readiness probe. Prefer hashed names, because `undo` then works.
- **Prefer files for secrets, variables for simple values.** Files can follow a renewal and do not appear
  in crash reports.
- **Never commit a Secret manifest.** base64 in Git is plain text in Git, for ever.
- **Mount a Secret only into the container that uses it,** not into every container of the Pod.
- **Fail early.** Leave references required. `optional: true` exists, but it turns a clear message into a
  strange behaviour later.

### When a ConfigMap is the wrong tool

A ConfigMap or Secret holds at most 1 MiB. Ours with more was refused:
`Too long: may not be more than 1048576 bytes`. Large data belongs in a volume or in object storage. Values
that change every few minutes, such as feature switches, belong in a service the app can ask, not in a
rollout. And if the real need is to prove an identity, use a token, not a password.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| The setting changed, the app did not | Environment variables are read at start | Roll out: hashed name, checksum, or `kubectl rollout restart` |
| Pods of one version behave differently | The ConfigMap was edited, and some Pods restarted since | Restart all, then use hashed names |
| `ContainerCreating` for minutes | The mounted ConfigMap or Secret does not exist | `kubectl describe pod`, look for `FailedMount` |
| `CreateContainerConfigError` | A variable refers to a missing object or a missing name in it | The event says which one |
| The password is right but refused | It was encoded with `echo`, which adds a line end | Use `printf`, or `kubectl create secret` |
| The Secret's plain value appears in `kubectl get -o yaml` | It was applied with `stringData`, and `kubectl apply` keeps a copy of the file in an annotation | Create it with `kubectl create`, or from a vault |

The fifth is easy to miss. These two differ only at the end, and the first contains an extra character:

```text
$ echo "demo-not-a-real-token" | base64      $ printf demo-not-a-real-token | base64
ZGVtby1ub3QtYS1yZWFsLXRva2VuCg==             ZGVtby1ub3QtYS1yZWFsLXRva2Vu
```

## Break it, then fix it

```bash
kubectl apply -f lessons/06-config-secrets/manifests/booking.yaml
kubectl apply -f lessons/06-config-secrets/manifests/broken.yaml
kubectl rollout status deployment/booking --timeout=20s
```

The app should now receive the payment token, but the rollout does not finish. Find the cause without
printing the token. Are customers affected meanwhile?

<details>
<summary>Hint</summary>

The new Pod's status is not `Pending` and not `CrashLoopBackOff`. Read the last event of that Pod, then
compare it with `kubectl describe secret payment`, which shows the names inside a Secret but not the values.

</details>

<details>
<summary>Solution</summary>

The Pod is in `CreateContainerConfigError`, and the event says
`couldn't find key payment-token in Secret lesson-06/payment`. The Secret exists, but the name inside it is
`token`. Change `key: payment-token` to `key: token` and apply again. Customers noticed nothing: because the
change was made in the Pod template, it became a rollout, and the old Pods kept serving.

</details>

## The story so far

The booking service runs in several copies, updates safely, has a stable name, and now takes its settings
from outside the image. The foundations are in place. But Kubernetes still knows very little about how the
app is doing. A Pod that hangs would keep its place, and an app that needs a minute to start could be
restarted for ever. Lesson 07 teaches the two to talk.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Environment variables | Simple, every language supports them | Fixed until the container restarts |
| Mounted files | Follow changes, hold large files | A delay of a minute or more, and the app must read again |
| Hashed names | Safe rollout and working rollback | Old objects to clean up |
| Checksum annotation | Works with a fixed name | `undo` does not restore the values |
| Immutable objects | No accidental edits, less load | Every change needs a new object |
| External secret store | One audited place, automatic renewal | Another system that must be available |

## Check yourself

**1. You change a ConfigMap that is used as an environment variable. When do the Pods see the new value?**

<details>
<summary>Answer</summary>

Each container sees it the next time it starts. That can be days later, after a crash or when a machine is
replaced, and each Pod gets it at a different moment. To decide the moment yourself, cause a rollout.

</details>

**2. The mounted file changed after 70 seconds, but the app still uses the old value. What now?**

<details>
<summary>Answer</summary>

The app read the file at its start and does not look again. Either it must watch the file, or you treat the
change like any other release and replace the Pods.

</details>

**3. A teammate says Secrets are encrypted, because the values are unreadable in YAML. What do you answer?**

<details>
<summary>Answer</summary>

They are base64, which anyone can reverse without a key. Whether they are encrypted in etcd depends on the
cluster's configuration, and even then the API returns the plain value to anyone with permission.

</details>

**4. You use a checksum annotation, and a bad setting is live. Does `kubectl rollout undo` help?**

<details>
<summary>Answer</summary>

No. It restores the old template and restarts the Pods, but they read the same ConfigMap, which still holds
the bad value. Correct the ConfigMap first. With hashed names, `undo` would have worked.

</details>

**5. Encryption at rest was turned on yesterday. Is last month's Secret encrypted?**

<details>
<summary>Answer</summary>

Not unless somebody wrote it again since. Encryption happens when an object is stored, so every existing
Secret must be rewritten once.

</details>

## Key points

- Keep settings out of the image, so that what you tested is what you ship.
- Environment variables are fixed when a container starts. Mounted files follow, about a minute later.
- Editing a ConfigMap in place is a release without a rollout.
- Hashed names make settings roll forward and back like code.
- base64 is an alphabet, not a lock. Permissions and encryption at rest do the protecting.
- The best secret is one you do not need: prefer a short-lived identity token.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-06
sed -i 's/Winter timetable in force/Welcome aboard/' \
  lessons/06-config-secrets/manifests/hashed/kustomization.yaml     # undo your edit
```

To check everything in this lesson automatically: `bash lessons/06-config-secrets/verify.sh`

## Read more

- [ConfigMaps](https://kubernetes.io/docs/concepts/configuration/configmap/)
- [Good practices for Kubernetes Secrets](https://kubernetes.io/docs/concepts/security/secrets-good-practices/)
- [Encrypting confidential data at rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/)
- [Projected volumes](https://kubernetes.io/docs/concepts/storage/projected-volumes/)
