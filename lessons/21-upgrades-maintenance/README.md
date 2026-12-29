# 21. Upgrades and maintenance: change the cluster while it works

[Previous: GitOps](../20-gitops/README.md) | [Course home](../../README.md) | [Next: CRDs, operators and policy](../22-crds-operators-policy/README.md)

**Time:** 90 to 120 minutes | **Runs on:** a separate practice cluster, about 2 GB of extra memory | **You need:** lessons 04, 09 and 12

**After this lesson you can** plan an upgrade that skips nothing, find what will break before it does, empty
a node without your users noticing, tell why a drain never ends, take and restore a backup of the cluster's
memory, and keep its certificates from expiring.

## In plain words

Where a canal meets a busy river, five locks lie side by side, and ships pass day and night. Every few years each lock
needs new gates. Nobody closes the canal for that. One lock is emptied and repaired while the others carry the traffic.

The control tower gets its new equipment first. It can still talk to locks with the old machinery, because it knows
both. The other way round is a gamble: a modern lock asks an old tower for things it has never heard of.

Before a lock closes, its light turns red and no new ship enters. The ships inside are asked to move to another lock,
but not all at once. Some come with a rule: "one fire boat must be ready at all times". If there are two, the second
waits until the first is ready in its new place. If there is only one, the repair waits for ever.

The tower also keeps the log: which ship lies where, who booked what, who holds which key. If the log burns, the ships
still float, but nobody knows where they belong. So somebody copies it regularly, keeps the copy in another town, and
has once tried to run the canal from the copy.

## Words you will meet

| Word | Meaning |
|---|---|
| Minor release | 1.37, 1.38: about three each year, with new features and removals |
| Patch release | 1.38.1, 1.38.2: about monthly, with fixes only |
| Version skew | The difference in version between parts of one cluster |
| Cordon | Mark a node so that it gets no new Pods |
| Drain | Cordon a node and politely move its Pods away |
| Eviction | A request to remove a Pod, which a disruption budget can refuse |
| kubeadm | The official tool that sets up and upgrades clusters; kind uses it inside |
| etcd | The database that holds every object of the cluster |
| Static Pod | A Pod that the kubelet starts from a file on the node, not from the API |

## The problem

A cluster cannot stay as it is. Each minor release gets about twelve months of fixes and two more for serious
problems. On 29 December 2026 the project maintains 1.38, 1.37 and 1.36, and 1.35 has just entered its last two
months. After that, a newly found security hole stays open.

Waiting does not make it easier, because you cannot jump. From 1.35 to 1.38 is three upgrades, one after the
other. So upgrading is not a project. It is a routine, and this lesson is about making it a boring one.

## How it works

### Who may be older than whom

A cluster cannot change all of its parts in the same second, so Kubernetes supports a mix. The API server is the
centre, and the others are measured against it. For an API server on 1.38:

| Part | May be | In words |
|---|---|---|
| Other API servers | 1.38, 1.37 | One minor version apart |
| Controller manager, scheduler | 1.38, 1.37 | Never newer than the API server, one older |
| kubelet, kube-proxy | 1.38, 1.37, 1.36, 1.35 | Never newer, up to three older |
| kubectl | 1.39, 1.38, 1.37 | One either way |

This is the [version skew policy](https://kubernetes.io/releases/version-skew-policy/). The order of an upgrade
follows from it: **the control plane first, then the nodes.** The new API server understands old kubelets. Nobody
promises the reverse. And because the control plane may not skip a minor version, neither can you.

![The order of an upgrade. 1: read the release notes and check for removed APIs and settings. 2: take a backup of etcd and test it. 3: upgrade the control plane by one minor version. 4: drain one node. 5: upgrade its kubelet. 6: open the node again. Steps 4 to 6 repeat for every node. If the drain is blocked by a disruption budget, step 5 is instead: stop and fix the app.](images/upgrade-order.png)

Does anything stop you from doing it wrong? We put a 1.38 kubelet under a 1.37 API server to see:

```text
NAME            STATUS   ROLES           VERSION
control-plane   Ready    control-plane   v1.37.0
worker          Ready    <none>          v1.37.0
worker2         Ready    <none>          v1.38.0
```

`Ready`, and it ran Pods. **The policy is not enforced.** It tells you what is tested. An unsupported mix can
work for weeks and then fail in a corner that nobody has tried.

### A cluster that you can break

Everything here happens in a second cluster, so your course cluster stays safe. [lab.sh](lab.sh) creates it with
Kubernetes 1.37, starts the booking app with four copies and a disruption budget, and adds a client that asks for
an answer about ten times a second until you stop it:

```bash
bash lessons/21-upgrades-maintenance/lab.sh up
export KUBECONFIG="$HOME/.kube/ferry-upgrade"
kubectl get nodes
```

Keep using this terminal: the `export` points `kubectl` at the practice cluster. In the outputs, node names are
shortened to `control-plane`, `worker` and `worker2`.

## Before: find what will break

The upgrade itself is a few commands. The preparation is the real work.

**Read the urgent part of the release notes.** Not every line, but always the removals and what they call
"urgent upgrade notes".

**Look for old API versions.** A minor release can stop serving an API version that was deprecated earlier. The
objects stay, but manifests, charts and scripts that ask for the old version fail. The API server keeps a list of
deprecated APIs that somebody has used since it started:

```bash
kubectl get endpoints booking      # use a deprecated API on purpose
kubectl get --raw /metrics | grep '^apiserver_requested_deprecated_apis'
```

```text
apiserver_requested_deprecated_apis{group="",removed_release="",resource="endpoints",subresource="",version="v1"} 1
```

Somebody asked for `Endpoints`, in this case us, which is deprecated since 1.33 in favour of `EndpointSlice`. `removed_release` is
empty: no removal is planned. If a version stands there, that is your deadline. The metric starts empty when the
API server restarts, so look at it over days, and search your files as well. The
[migration guide](https://kubernetes.io/docs/reference/using-api/deprecation-guide/) lists every removal and its
replacement.

**Look for removed settings.** This one is quieter and does more damage. A *feature gate* is a switch for a new
feature. When the feature is stable, the switch stays for a few releases without effect, and is then removed.
Kubernetes 1.38 removed a batch, `NodeSwap` among them. We gave one node this setting on 1.37:

```yaml
featureGates:
  NodeSwap: true
```

The 1.37 kubelet started and left one line in its log:

```text
"Warning: setting GA feature gate. It will be removed in a future release." featureGate="NodeSwap" value=true
```

Then we installed the 1.38 kubelet with the same configuration:

```text
panic: failed to merge global and in-flight KubeletConfiguration while setting defaults, error: unrecognized
feature gate: NodeSwap
```

It crashed every two seconds, and the node became `NotReady`. A line that did nothing at all took the node away.
With the line removed, the node was back in seconds. So before you upgrade, compare every `featureGates` entry and
every command line flag with the release notes, and always **upgrade one node first** and look at it.

**Update what lives in the cluster.** Network plugin, ingress or gateway, operators, metrics-server: each supports
a range of Kubernetes versions. Usually you update them before the cluster.

**Protect the cluster's own DNS.** Every app looks up names with CoreDNS. It has two Pods, and in a kubeadm cluster no
disruption budget, so a drain may stop both at the same moment. On our practice cluster they even ran on the same node.
Give them a budget, as you do for your own apps (lesson 12):

```bash
kubectl -n kube-system get pods -l k8s-app=kube-dns -o wide
kubectl -n kube-system create poddisruptionbudget coredns --selector=k8s-app=kube-dns --max-unavailable=1
```

**Take a backup** of the cluster's memory. The end of this lesson explains what this does and how to use it. Do it now
all the same, because an upgrade without a backup has no way back:

```bash
bash lessons/21-upgrades-maintenance/lab.sh snapshot
```

## Step one: the control plane

Our cluster was built with **kubeadm**, like many that people run themselves. Install the new kubeadm on the
control plane node, then ask it for a plan. The script downloads it from `dl.k8s.io` and checks its checksum. On a
real machine you would use the package `kubeadm` from `pkgs.k8s.io`.

```bash
bash lessons/21-upgrades-maintenance/lab.sh install ferry-upgrade-control-plane kubeadm
docker exec ferry-upgrade-control-plane kubeadm upgrade plan v1.38.0 \
  --ignore-preflight-errors=SystemVerification
```

The last option belongs to this practice cluster only. kubeadm wants to check the settings of the Linux kernel.
Our nodes are containers that borrow the kernel of your machine, and some machines do not show those settings.
On a real node, leave the option out and take a failed check seriously.

```text
Components that must be upgraded manually after you have upgraded the control plane with 'kubeadm upgrade apply':
COMPONENT   NODE            CURRENT   TARGET
kubelet     control-plane   v1.37.0   v1.38.0
kubelet     worker          v1.37.0   v1.38.0
kubelet     worker2         v1.37.0   v1.38.0

COMPONENT                 NODE            CURRENT   TARGET
kube-apiserver            control-plane   v1.37.0   v1.38.0
kube-controller-manager   control-plane   v1.37.0   v1.38.0
kube-scheduler            control-plane   v1.37.0   v1.38.0
kube-proxy                                1.37.0    v1.38.0
CoreDNS                                   v1.14.6   v1.15.0
etcd                      control-plane   3.7.0-0   3.7.3-0
```

The plan changes nothing. It shows two groups: what kubeadm will do, and what is left for you. Now do it:

```bash
bash lessons/21-upgrades-maintenance/lab.sh control-plane
```

Apart from that option, the script runs these commands, which are the same as on a real machine:

```text
kubeadm config images pull --kubernetes-version v1.38.0    # download first, so the gap is shorter
kubeadm upgrade apply v1.38.0 --yes
kubectl drain NODE --ignore-daemonsets                     # then, for this node's own kubelet:
# install the new kubelet and kubectl
systemctl daemon-reload && systemctl restart kubelet
kubectl uncordon NODE
```

The API server, the scheduler, the controller manager and etcd run as **static Pods**: the kubelet starts them
from files in `/etc/kubernetes/manifests`. kubeadm replaces one file at a time, waits until the new version is
healthy, and puts the old file back if it is not.

```text
[upgrade/staticpods] Component "etcd" upgraded successfully!
[upgrade/staticpods] Component "kube-apiserver" upgraded successfully!
[upgrade/staticpods] Component "kube-controller-manager" upgraded successfully!
[upgrade/staticpods] Component "kube-scheduler" upgraded successfully!
[upgrade] SUCCESS! A control plane node of your cluster was upgraded to "v1.38.0".
```

### What your users notice

We did the whole upgrade eleven times, and the client kept talking to the app until the last node was finished, about
3,000 requests in most runs. In four of the runs we also asked the API server twice a second whether it was well:

| | Result |
|---|---|
| The API server did not answer for | 106 to 154 seconds in each of the four runs |
| Requests lost in 7 runs without a budget for DNS | 0, 0, 0, 2, 2, 2 and 15 |
| Requests lost in 4 runs with the budget | 0, 0, 0 and 3 |

**The cluster had no brain for almost two minutes, and the customers hardly noticed.** Running Pods do not need
the API server. What does not work in that time is change: no new Pods, no scaling, no replacement for a Pod that
dies. With three control plane nodes, the others answer while one is upgraded, and that is why serious clusters
have three.

Wherever we looked at a lost request, it said `bad address 'booking'`. The app was fine, but its name could not be
looked up. In the runs without a budget we saw drains evict both DNS Pods together, and that is what the budget
prevents. It does not bring the losses down to zero, and our numbers are too few to say how much it helps. So do both:
give DNS a budget, and let your apps try again once.

> **A message that looks like a disaster.** When we ran a command a few seconds after the kubelet on the control
> plane had been replaced, it failed with `nodes is forbidden: User "kubernetes-admin" cannot list resource "nodes"
> ... clusterrole "cluster-admin" not found`. Nothing was deleted. The new kubelet restarts every container on its
> node, the API server too, and a freshly started API server has not read its permission rules yet. Wait until
> `kubectl get --raw /readyz` has answered `ok` several times.

At this point the cluster is mixed: control plane 1.38, workers 1.37. That is supported, and you may stop here
until tomorrow.

## Step two: the nodes, one at a time

A kubelet's minor version must not be changed under running Pods. So the node is emptied first.

### Cordon and drain

`kubectl cordon NODE` closes a node for new Pods. Those already there stay. `kubectl drain NODE` closes it and then
asks for the **eviction** of each Pod. Their Deployments create replacements, and the scheduler places these on
other nodes. Three groups are treated specially:

- **DaemonSet Pods** (lesson 10) belong to the node and would come straight back. Drain stops with an error until
  you say `--ignore-daemonsets`.
- **Pods without an owner** would be gone for ever. Drain refuses to touch them:
  `cannot delete Pods that declare no controller (use --force to override)`. If you see this, somebody started a Pod
  by hand. Find out who before you use `--force`.
- **Pods with an `emptyDir`** would lose what is in it (lesson 09), so drain refuses them as well:
  `cannot delete Pods with local storage (use --delete-emptydir-data to override)`. If the folder only holds a cache or
  scratch files, add `--delete-emptydir-data`. The option means what it says: the data is gone.

### Upgrade a worker

On a real machine, these are the steps for each worker:

```text
# install the new kubeadm
kubeadm upgrade node                       # fetches the new kubelet configuration for this node
kubectl drain NODE --ignore-daemonsets     # from your own computer
# install the new kubelet and kubectl
systemctl daemon-reload && systemctl restart kubelet
kubectl uncordon NODE                      # from your own computer
```

Compare this with the control plane: there it was `kubeadm upgrade apply`, once, for the whole cluster. On every other
node it is `kubeadm upgrade node`, which only adapts that node. The script does all of it for the first worker:

```bash
bash lessons/21-upgrades-maintenance/lab.sh worker ferry-upgrade-worker
```

```text
[upgrade/kubelet-config] The kubelet configuration for this node was successfully upgraded!
node/worker cordoned
evicting pod default/booking-dd4d84488-9msf4
evicting pod default/booking-dd4d84488-nfbnl
error when evicting pods/"booking-dd4d84488-nfbnl" -n "default" (will retry after 5s): Cannot evict pod as it
would violate the pod's disruption budget.
...
pod/booking-dd4d84488-9msf4 evicted
evicting pod default/booking-dd4d84488-nfbnl
pod/booking-dd4d84488-nfbnl evicted
node/worker drained
node/worker uncordoned
```

The line with `error` is not an error. It is the PodDisruptionBudget from lesson 12 at work: `maxUnavailable: 1`
lets one booking Pod go, and the second has to wait until the replacement of the first is ready. Drain simply tries
again every five seconds. The whole node took less than a minute.

Do the same with `ferry-upgrade-worker2`, look at the result, and stop the client:

```bash
bash lessons/21-upgrades-maintenance/lab.sh worker ferry-upgrade-worker2
kubectl get nodes
kubectl get pods -o wide
bash lessons/21-upgrades-maintenance/lab.sh client
```

```text
NAME            STATUS   ROLES           AGE     VERSION
control-plane   Ready    control-plane   9m12s   v1.38.0
worker          Ready    <none>          8m57s   v1.38.0
worker2         Ready    <none>          8m57s   v1.38.0

booking-dd4d84488-8d4st   worker
booking-dd4d84488-fcztr   worker
booking-dd4d84488-nn989   worker
booking-dd4d84488-s4ktv   worker

ok=3150 failed=0
```

Every node is new, and the app kept answering. But look at the Pods: **all four are on one node.** When the last node
was emptied, everything moved to the first, and nobody moves it back (lesson 12). The upgrade is complete when you
have restored the balance:

```bash
kubectl rollout restart deployment/booking
kubectl rollout status deployment/booking
```

### New nodes instead of changed ones

In a cloud you rarely change a node. You create a new one with the new version, drain the old one and delete it.
You end up with a clean machine, and going back is easy as long as the old nodes exist. It costs some extra
machines for an hour. Managed services do exactly this for you, and they respect your budgets while doing it, so
the next section is still your problem.

There is no way back for the control plane. `kubeadm upgrade` has no downgrade. If a new minor version is bad for
you, the options are a fix forward or a restore from backup. That is a good reason to have a test cluster that is
always one step ahead.

## A drain that never ends

A budget can say no for ever. Two cases cover most of what you will meet.

**One copy, and a budget that wants one copy.** Try [manifests/broken.yaml](manifests/broken.yaml):

```bash
kubectl apply -f lessons/21-upgrades-maintenance/manifests/broken.yaml
kubectl rollout status deployment/lighthouse
kubectl get poddisruptionbudget
```

```text
NAME         MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS   AGE
booking      N/A             1                 1                     11m
lighthouse   1               N/A               0                     1s
```

`ALLOWED DISRUPTIONS 0` with everything healthy is the warning. Drain the node on which it runs, with a time limit:

```bash
NODE=$(kubectl get pod -l app=lighthouse -o jsonpath='{.items[0].spec.nodeName}')
kubectl drain "$NODE" --ignore-daemonsets --timeout=20s
```

```text
error when evicting pods/"lighthouse-696bb88b6d-m9txx" -n "default" (will retry after 5s): Cannot evict pod as it
would violate the pod's disruption budget.
...
error: unable to drain node "worker2" due to error: ... global timeout reached: 20s
```

Without `--timeout` it would go on until you stop it. A managed service in this situation waits, and then either
gives up on the upgrade or removes the Pod by force. Look for zeros **before** you start:

```bash
kubectl get poddisruptionbudget --all-namespaces
```

After a drain that failed, the node is still cordoned. Do not forget to open it again:

```bash
kubectl uncordon "$NODE"
```

**An app that is already broken.** Two copies, neither of them ready because of a wrong probe, and a reasonable
budget of `maxUnavailable: 1`:

```text
NAME   MIN AVAILABLE   MAX UNAVAILABLE   ALLOWED DISRUPTIONS
sick   N/A             1                 0
```

The budget is used up by the failure, so the drain waits for an app that will never recover. A broken test app
blocks the upgrade of the whole cluster. One line solves it, and it is stable since 1.31:

```yaml
spec:
  unhealthyPodEvictionPolicy: AlwaysAllow
```

With it, a Pod that is not ready may always be evicted, and the drain finished at once. Put it in every budget,
unless your app needs time to repair its data and must not be disturbed while it does.

## The cluster's memory: etcd

Everything you ever applied is stored in **etcd**. Lose it, and the containers keep running for a while, but the
cluster has forgotten all of them. If you run the control plane yourself, its backup is your job. A managed service
does it for you.

### Take a snapshot

You did this once before the upgrade. Do it again, so that there is a recent state to go back to:

```bash
bash lessons/21-upgrades-maintenance/lab.sh snapshot
```

The core of it is one command inside the etcd Pod. The certificates prove that you may read everything:

```text
etcdctl --endpoints=https://127.0.0.1:2379 --cacert=.../ca.crt --cert=.../server.crt --key=.../server.key \
  snapshot save /var/lib/etcd/snapshot.db
```

```text
┌──────────┬──────────┬────────────┬────────────┬─────────┐
│   HASH   │ REVISION │ TOTAL KEYS │ TOTAL SIZE │ VERSION │
├──────────┼──────────┼────────────┼────────────┼─────────┤
│ 9b5f2f4e │     2196 │        690 │     5.4 MB │   3.7.0 │
└──────────┴──────────┴────────────┴────────────┴─────────┘
```

It took a third of a second and disturbed nobody. Now a question: who may read that file? We created a Secret, took
a snapshot and searched the file:

```text
$ grep -a -o 'not-a-real-pin-4417' /root/snapshot.db
not-a-real-pin-4417
```

**A snapshot contains every Secret of the cluster in readable form**, unless you have set up
[encryption at rest](https://kubernetes.io/docs/tasks/administer-cluster/encrypt-data/). Treat the file like the
master key: encrypt it, limit who can read it, and store it somewhere other than the cluster. Back up
`/etc/kubernetes/pki` in the same way. Without the cluster's certificate authority, a restore on a new machine is
much harder.

### Restore it

Change something, so that you can see the difference, then go back:

```bash
kubectl create configmap after --from-literal=note=lost
kubectl delete deployment booking
bash lessons/21-upgrades-maintenance/lab.sh restore
kubectl get configmap,deployment
sleep 60
kubectl get pods -l app=booking
```

```text
NAME                         READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/booking      4/4     4            4           6m32s

NAME                      READY   STATUS      RESTARTS   AGE
booking-f4996454f-5jwkr   0/1     Completed   0          101s
booking-f4996454f-dlw9h   1/1     Running     0          36s
booking-f4996454f-dm6ps   1/1     Running     0          36s
booking-f4996454f-krwlk   0/1     Completed   0          107s
booking-f4996454f-lnxzv   0/1     Completed   0          112s
booking-f4996454f-p95gt   0/1     Completed   0          112s
booking-f4996454f-v85kk   1/1     Running     0          36s
booking-f4996454f-vwfwd   1/1     Running     0          36s
```

**Do not trust the first `4/4`.** You had just deleted the Deployment, and not one of its Pods was running at that moment.
The snapshot contains the **status** as well as the wish, so the API server repeats what was true when the snapshot was
taken. It takes the kubelets and controllers a little while to look at reality: the four old Pods are found stopped
(`Completed`), and four new ones are started. After a restore, look at the Pods and test the app, not only the summary.

The script does what you would do by hand, and the order matters:

1. **Stop the control plane**, by moving the static Pod files out of `/etc/kubernetes/manifests`. Restoring under a
   running API server leaves it with a wrong picture of the world.
2. **Restore into an empty folder**, and keep the old one until you are satisfied:

   ```text
   etcdutl snapshot restore /root/snapshot.db --data-dir /var/lib/etcd \
     --name NODE --initial-cluster NODE=https://IP:2380 --initial-advertise-peer-urls https://IP:2380 \
     --bump-revision 1000000000 --mark-compacted
   ```

3. **Move the files back**, and wait for the API server.

The last two options are easily forgotten. Every change in etcd has a number, and controllers remember the last one
they saw. After a plain restore the numbers start again from an older point, and a controller may believe that it
already knows everything. The options jump far ahead and declare all earlier numbers invalid, so everybody reads
again from the start. etcd [recommends them](https://etcd.io/docs/v3.7/op-guide/recovery/#restoring-with-revision-bump)
for Kubernetes.

On our cluster the restore took 46 to 53 seconds. The result:

- The deleted `booking` Deployment was back, with new Pods.
- The `after` ConfigMap was gone, as expected.
- A healthy Pod that had been created after the snapshot was **stopped**. The kubelet asked what should run on its
  node, the Pod was not on the list, and so it was removed.

So a restore does not only bring things back. It undoes everything since the snapshot, for everybody. For one lost
namespace, applying the files from Git (lesson 20) is almost always better. And etcd holds objects, not your
volumes: the bookings and the fares from lesson 09 need a backup of their own.

## Certificates

The parts of a cluster prove who they are with certificates, and certificates expire:

```bash
docker exec ferry-upgrade-control-plane kubeadm certs check-expiration
```

```text
CERTIFICATE                EXPIRES                  RESIDUAL TIME   CERTIFICATE AUTHORITY
admin.conf                 Dec 29, 2027 12:23 UTC   364d            ca
apiserver                  Dec 29, 2027 12:23 UTC   364d            ca
apiserver-etcd-client      Dec 29, 2027 12:23 UTC   364d            etcd-ca
etcd-server                Dec 29, 2027 12:23 UTC   364d            etcd-ca
...
CERTIFICATE AUTHORITY   EXPIRES                  RESIDUAL TIME
ca                      Dec 26, 2036 12:20 UTC   9y
```

One year for the certificates, ten for the authority that signs them. Look at the times: the authority was made at
12:20 when the cluster was created, the others at 12:23, **during the upgrade**. `kubeadm upgrade` renews them. A
cluster that is upgraded at least once a year never meets this problem. A cluster that is left alone stops working on
its first birthday, usually with `x509: certificate has expired`.

If you are close to that date and cannot upgrade, `kubeadm certs renew all` makes new ones. It ends with a sentence
that is easy to miss: you must restart the API server, the controller manager, the scheduler and etcd, or they keep
using the old ones. Your own `admin.conf` changes too, so copy it again. Kubelets renew their client certificate by
themselves.

## Design guidance

- **Upgrade on a calendar,** for example each minor version two or three months after it appears, and patch
  releases monthly. Small steps are easier than large ones.
- **Always to the newest patch,** on both sides: first the last patch of your present version, then the last patch
  of the next.
- **Have a cluster that goes first,** with the same add-ons and the same budgets as production.
- **Give every app two copies, a readiness probe, a budget and a graceful stop.** Together, these make a drain
  invisible. Any one that is missing shows on upgrade day.
- **Look at `ALLOWED DISRUPTIONS` every week,** not on the day.
- **Give the cluster's DNS a budget too,** and check that its Pods are on different nodes.
- **Restore a backup twice a year** on a practice cluster. Until you have done it, you have a file, not a backup.
- **Consider not running the control plane yourself.** Backup, certificates and half of this lesson then belong to
  somebody else. Nodes, budgets and removed APIs stay with you.

> **Newer than this lesson:** Kubernetes 1.38 has an alpha API called `EvictionRequest`. It lets an app take part in
> its own eviction, for example to start a replacement first. It is off by default, and `kubectl drain` does not use
> it yet.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Drain repeats `would violate the pod's disruption budget` | Normal for a while; for ever if `ALLOWED DISRUPTIONS` stays 0 | More copies, or change the budget |
| `cannot delete Pods that declare no controller` | A Pod started by hand | Find its owner, then `--force` |
| `cannot delete Pods with local storage` | A Pod with an `emptyDir` | `--delete-emptydir-data`, if you can lose its content |
| Node `NotReady` after the new kubelet | Removed feature gate or flag in its configuration | `journalctl -u kubelet`, remove the line |
| `bad address` or `no such host` during a drain | DNS Pods were evicted, perhaps all together | A budget for CoreDNS, and one retry in the app |
| `cluster-admin not found` right after an upgrade | The API server has just started | Wait for `/readyz` |
| `no matches for kind ... in version ...` | A removed API version in your file | Use the version from the migration guide |
| No Pods are placed on a healthy node | Still cordoned from a drain that failed | `kubectl uncordon` |
| `x509: certificate has expired` | Not upgraded for a year | `kubeadm certs renew all`, restart the control plane |

## Break it, then fix it

The `lighthouse` from the section above blocks every drain of its node. It must keep its budget, because a
colleague insists that one copy is always there. Make the drain work, and keep the promise.

```bash
NODE=$(kubectl get pod -l app=lighthouse -o jsonpath='{.items[0].spec.nodeName}')
kubectl drain "$NODE" --ignore-daemonsets --timeout=20s
```

<details>
<summary>Hint</summary>

The budget is not wrong. What would have to be true for one Pod to leave while one is still there?

</details>

<details>
<summary>Solution</summary>

Run two copies. Then one can go while the other serves:

```bash
kubectl scale deployment lighthouse --replicas=2
kubectl rollout status deployment/lighthouse
kubectl drain "$NODE" --ignore-daemonsets --timeout=60s
kubectl uncordon "$NODE"
```

The node is cordoned from the first attempt, so the new copy is placed elsewhere without further help. Use
`maxUnavailable: 1` instead of `minAvailable: 1` in new budgets. With one copy it allows the eviction and accepts a
short gap, and with ten copies it still means one at a time.

If the app truly cannot have two copies, no budget will save you. Then agree on a time with the owner, delete the
budget, drain, and put it back.

</details>

## The story so far

The booking service has now survived something that most teams postpone: a new version of the platform under its
feet, while customers kept booking. You can also bring the cluster back after a bad day. Part 5 changes the
perspective. Until now you used what Kubernetes offers, and in lesson 22 you teach it new words.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Upgrade each release | Small changes, always supported | Work three times a year |
| Upgrade once a year | Fewer interruptions of your plans | Three upgrades in a row, more removals at once |
| Change nodes in place | No extra machines | Slower, old leftovers stay |
| Replace nodes | Clean machines, easy way back | Extra capacity for a while |
| Strict budgets | Users notice nothing | Slower drains, and some that never end |
| Managed control plane | No etcd, no certificates | Less control over the date |

## Check yourself

**1. The cluster runs 1.36. How do you get to 1.38?**

<details>
<summary>Answer</summary>

First the control plane to 1.37, then to 1.38. The kubelets may stay on 1.36 meanwhile, because they may be up to
three minor versions older, but do not leave them there.

</details>

**2. Why the control plane first?**

<details>
<summary>Answer</summary>

A new API server supports older kubelets. A kubelet that is newer than its API server is not supported, even though
nothing stops you from starting one.

</details>

**3. The API server is down for a minute during the upgrade. What happens to your customers?**

<details>
<summary>Answer</summary>

Nothing, as long as no Pod fails. Running Pods and existing network rules do not need it. New Pods, scaling and
replacements have to wait.

</details>

**4. A drain has been running for an hour. What do you look at first?**

<details>
<summary>Answer</summary>

`kubectl get poddisruptionbudget --all-namespaces`, and there the rows with `ALLOWED DISRUPTIONS 0`. Either the app
has no spare copy, or some of its Pods are not ready.

</details>

**5. Someone deleted a namespace this morning. You have an etcd snapshot from last night. Do you restore it?**

<details>
<summary>Answer</summary>

Hardly ever. It would undo everything that every team did since last night. Apply the namespace again from Git. The
snapshot is for the loss of the whole cluster.

</details>

**6. A cluster has run without a problem and without an upgrade for eleven months. What is about to happen?**

<details>
<summary>Answer</summary>

If it was made with kubeadm, its certificates expire after twelve months and its parts stop trusting each other. An
upgrade, even to a newer patch, renews them.

</details>

## Key points

- One minor version at a time: control plane first, then the nodes.
- Most of the work is before: removed APIs, removed settings, add-ons, backup.
- A drain asks politely. Budgets, copies and readiness probes make it invisible.
- `ALLOWED DISRUPTIONS 0` is a blocked upgrade that has not happened yet.
- Running apps survive without the control plane, but nothing can change.
- An etcd snapshot holds all objects and all Secrets, but not your volumes. Restoring it undoes everybody's work.
- Regular upgrades renew the certificates.

## Clean up

```bash
bash lessons/21-upgrades-maintenance/lab.sh down
unset KUBECONFIG
kubectl config get-contexts
```

If you had set `KUBECONFIG` to something else before, set it back to that instead.

To check everything in this lesson automatically: `bash lessons/21-upgrades-maintenance/verify.sh`. It creates its
own practice cluster, does the whole upgrade and takes 5 to 10 minutes.

## Read more

- [Version skew policy](https://kubernetes.io/releases/version-skew-policy/)
- [Upgrading kubeadm clusters](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-upgrade/)
- [Deprecated API migration guide](https://kubernetes.io/docs/reference/using-api/deprecation-guide/)
- [Safely drain a node](https://kubernetes.io/docs/tasks/administer-cluster/safely-drain-node/)
- [Operating etcd](https://kubernetes.io/docs/tasks/administer-cluster/configure-upgrade-etcd/)
- [Certificates with kubeadm](https://kubernetes.io/docs/tasks/administer-cluster/kubeadm/kubeadm-certs/)
