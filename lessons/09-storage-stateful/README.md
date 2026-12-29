# 09. Storage and StatefulSets: data that outlives a Pod

[Previous: Resources](../08-resources/README.md) | [Course home](../../README.md) | [Next: Jobs and DaemonSets](../10-jobs-daemonsets/README.md)

**Time:** 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 and 05

**After this lesson you can** give an app a disk that survives its Pod, explain which events destroy
data and which do not, rescue a volume that somebody released by mistake, run copies that each keep
their own name and disk, and decide whether a database belongs in your cluster.

## In plain words

You sort parcels in a warehouse. While you work you have a table. Everything on it is within reach, but
the table comes with the shift: when you go home it is wiped clean for the next person. If you only
swap your gloves, the table stays as it was. If your shift ends, whatever you left on it is gone.

For things that must last, you rent a storage unit. You do not pick a door yourself. You fill in a form
that says how much room you need and what kind, and the warehouse finds or builds a unit and writes its
number on your form. From then on the form is what matters. Tomorrow a colleague can show the same form
and open the same unit.

Two warnings come with it. The unit is in **this** building, so if the building floods, the form will
not help you. And if you tear up the form, the warehouse may assume you are finished and empty the unit.

This lesson is about the table, the form, the unit, and those two warnings.

## Words you will meet

| Word | Meaning |
|---|---|
| Volume | A folder that Kubernetes mounts into a container |
| emptyDir | A volume that is created empty with a Pod and deleted with it |
| PersistentVolume (PV) | A piece of real storage, known to the cluster, with a life of its own |
| PersistentVolumeClaim (PVC, or claim) | A request for storage: how much and how it will be used |
| StorageClass | A kind of storage on offer, and who creates it |
| Provisioner | The program that creates volumes for a StorageClass |
| Access mode | Who may use a volume at the same time |
| Reclaim policy | What happens to the data when its claim is deleted |
| StatefulSet | Like a Deployment, but every Pod keeps its own number, name and claim |
| Headless Service | A Service without a shared address; DNS returns the Pods themselves |

## The problem

Until now the booking service kept its bookings in memory. Replace the Pod and every customer is
forgotten. The app can also write to a file: set `DATA_DIR` and it appends each booking to
`bookings.jsonl` in that folder. So the question becomes where that folder is, and how long it lives.

A container has its own file system, but that is thrown away when the container is replaced. The folder
has to come from outside. That is what a **volume** is.

Set up a namespace and a small client to talk to the app:

```bash
kubectl create namespace lesson-09
kubectl config set-context --current --namespace lesson-09
kubectl run client --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 --restart=Never -- sleep 86400
kubectl wait --for=condition=Ready pod/client
```

In the outputs below, node names are shortened to `worker` and `worker2`. Yours have the name of your
cluster in front of them.

## How it works

### The table: emptyDir

The simplest volume is an `emptyDir`. [manifests/emptydir.yaml](manifests/emptydir.yaml) mounts one at
`/data`:

```yaml
      containers:
        - name: booking
          image: ferry/booking:v1
          env:
            - name: DATA_DIR
              value: /data
          volumeMounts:
            - name: data
              mountPath: /data        # where the container sees it
      volumes:
        - name: data
          emptyDir: {}                # what it is
```

A volume always has these two halves: the Pod says what it is, the container says where to mount it.

```bash
kubectl apply -f lessons/09-storage-stateful/manifests/emptydir.yaml
kubectl rollout status deployment/booking
kubectl exec client -- wget -qO- --post-data= 'http://booking/bookings?name=Ana'
kubectl exec client -- wget -qO- --post-data= 'http://booking/bookings?name=Bilal'
kubectl exec client -- wget -qO- http://booking/bookings
```

```text
[{"name":"Ana","at":"2026-12-29T11:34:39.399007466Z"},{"name":"Bilal","at":"2026-12-29T11:34:39.913772553Z"}]
```

Two things can now go wrong, and they end differently. First we stopped only the **container**, as if
the program had crashed. The Pod stayed, and Kubernetes started a new container inside it:

```text
NAME                       READY   STATUS    RESTARTS     AGE
booking-54cb4bbc8f-thrqk   1/1     Running   1 (7s ago)   16s

[{"name":"Ana","at":"2026-12-29T11:34:39.399007466Z"},{"name":"Bilal","at":"2026-12-29T11:34:39.913772553Z"}]
```

Both bookings are there. Then we deleted the **Pod**:

```bash
kubectl delete pod -l app=booking
kubectl rollout status deployment/booking
kubectl exec client -- wget -qO- http://booking/bookings
```

```text
[]
```

An `emptyDir` belongs to the Pod. It survives a crash inside the Pod and nothing more. A new version, a
drained node or a scale-down all replace Pods, so all of them empty the table. That makes `emptyDir`
right for scratch space, caches and files shared between two containers of one Pod, and wrong for
anything you would miss.

### The form: a claim

To keep data you separate its life from the Pod's life. Kubernetes uses two objects for that, so that
two people can each do their own job:

- The **claim** is written by you. It says what the app needs.
- The **PersistentVolume** describes real storage. It is usually created for you by a **provisioner**,
  following the rules in a **StorageClass** that whoever runs the cluster has set up.

[manifests/claim.yaml](manifests/claim.yaml) is the whole request:

```yaml
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: booking-data
spec:
  accessModes:
    - ReadWriteOnce
  resources:
    requests:
      storage: 100Mi
```

There is no `storageClassName`, so the cluster's default class is used. The same request works on your
laptop and in a cloud, because only the class behind it differs. Ask for it:

```bash
kubectl delete -f lessons/09-storage-stateful/manifests/emptydir.yaml
kubectl apply -f lessons/09-storage-stateful/manifests/claim.yaml
kubectl get pvc
kubectl describe pvc booking-data
```

```text
NAME           STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS   AGE
booking-data   Pending                                      standard       3s

  Normal  WaitForFirstConsumer  3s  persistentvolume-controller  waiting for first consumer to be created before binding
```

`Pending` looks like a fault and is not one. The next picture shows why.

![Claim to volume in numbered steps. 1: you create a claim. 2: the claim waits. 3: a Pod that uses the claim arrives and the scheduler picks a node. 4: the provisioner creates a volume that this node can reach. 5: claim and volume are bound and the Pod starts.](images/claim-to-volume.png)

### Why the claim waits

Look at the class:

```bash
kubectl get storageclass standard -o yaml
```

```yaml
provisioner: rancher.io/local-path
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
```

`volumeBindingMode` decides **when** the volume is created. With `Immediate`, it is created as soon as
the claim exists, before anybody knows where the Pod will run. If the storage can only be reached from
one zone or one node, the choice may be the wrong one, and the Pod can then never start.
`WaitForFirstConsumer` turns the order round: first the scheduler chooses a node for the Pod, then the
volume is created where that node can use it. Prefer it for anything tied to a place. On our cluster
`Immediate` does not even work, because the provisioner has to be told a node:

```text
ProvisioningFailed   failed to provision volume ...: configuration error, no node was specified
```

Now start the app. [manifests/booking.yaml](manifests/booking.yaml) is the same Deployment with a
different second half:

```yaml
      volumes:
        - name: data
          persistentVolumeClaim:
            claimName: booking-data
```

```bash
kubectl apply -f lessons/09-storage-stateful/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl get pvc,pv
```

```text
NAME                                 STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   AGE
persistentvolumeclaim/booking-data   Bound    pvc-b35f8cd4-56b2-4d38-9978-c37a4885d528   100Mi      RWO            standard       23s

NAME                                                        CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS   CLAIM             AGE
persistentvolume/pvc-b35f8cd4-56b2-4d38-9978-c37a4885d528   100Mi      RWO            Delete           Bound    .../booking-data  3s
```

`Bound` means that this claim and this volume belong to each other and to nobody else. Add Ana and Bilal
again, delete the Pod, and read the list:

```bash
kubectl exec client -- wget -qO- --post-data= 'http://booking/bookings?name=Ana'
kubectl exec client -- wget -qO- --post-data= 'http://booking/bookings?name=Bilal'
kubectl delete pod -l app=booking
kubectl rollout status deployment/booking
kubectl exec client -- wget -qO- http://booking/bookings
```

```text
[{"name":"Ana","at":"2026-12-29T11:35:31.538458332Z"},{"name":"Bilal","at":"2026-12-29T11:35:31.729390636Z"}]
```

The Pod is new. The data is not.

The Deployment also has `strategy: type: Recreate`. A rolling update would start the new Pod while the
old one still has the file open, and this app is not built for two writers. The next section shows what
happens then.

### Who may use it: access modes

| Mode | Short | Meaning |
|---|---|---|
| `ReadWriteOnce` | RWO | Read and write, from **one node** |
| `ReadWriteOncePod` | RWOP | Read and write, from **one Pod** in the whole cluster (stable since 1.29) |
| `ReadOnlyMany` | ROX | Read only, from many nodes |
| `ReadWriteMany` | RWX | Read and write, from many nodes; needs shared storage such as a network file system |

Almost everybody reads `ReadWriteOnce` as "one Pod". It says one node. We scaled the Deployment to two:

```text
NAME                       READY   STATUS    AGE   NODE
booking-7b5b654769-gwwnh   1/1     Running   1s    worker
booking-7b5b654769-h66tb   1/1     Running   25s   worker
```

Both run, and both write to the same file. Then we sent six bookings, `g1` to `g6`, through the Service
and asked each Pod for its list:

| Asked | Bookings it knows |
|---|---|
| `booking-...-h66tb` | Ana, Bilal, g1, g2, g3, g4, g5 |
| `booking-...-gwwnh` | Ana, Bilal, g6 |
| The file on disk | Ana, Bilal, g1, g2, g3, g4, g5, g6 |

Nothing crashed and no warning appeared. Each copy read the file once, when it started, and does not
know that a neighbour is adding to it. **Sharing a disk does not make an app share its data.** Here only
the answers differ. With a program that rewrites its files, the file itself can be destroyed.

`ReadWriteOncePod` is the mode that keeps the promise people expect. A second Pod is refused:

```text
0/3 nodes are available: 1 node(s) had untolerated taint(s), 2 node(s) unavailable due to
PersistentVolumeClaim with ReadWriteOncePod access mode already in-use by another pod.
```

Not every storage system can do every mode. Asking our class for `ReadWriteMany` leaves the claim
`Pending` with `NodePath only supports ReadWriteOnce and ReadWriteOncePod (1.22+) access modes`.

## What the default class does not tell you

Our `standard` class is the **local-path provisioner**, which is part of every kind cluster. For each
claim it makes a folder on the node's own disk. That is perfect for learning and it has limits you must
know, because nothing warns you about them.

**The size is not enforced.** We wrote a 300 MB file into the 100 MiB claim:

```text
314572800 bytes (300.0MB) copied, 0.812355 seconds, 369.3MB/s
Filesystem                Size      Used Available Use% Mounted on
/dev/sdd               1006.9G    207.5G    748.2G  22% /data
```

The container sees the whole disk of the node. One careless app can fill it for everybody. Storage that
hands out real disks does enforce the size.

**It cannot grow a claim.** On storage that supports it, you raise the number in the claim and the
volume is expanded, often while the app runs. The class must say `allowVolumeExpansion: true`. Ours does
not:

```text
persistentvolumeclaims "booking-data" is forbidden: only dynamically provisioned pvc can be resized and
the storageclass that provisions the pvc must support resize
```

Expansion goes one way. A claim cannot be made smaller than its volume.

**It cannot take snapshots.** A `VolumeSnapshot` is a picture of a volume at one moment, from which you
can create a new claim. Snapshots are not part of core Kubernetes: the cluster needs extra resource
types, a snapshot controller and a storage driver that uses the
[Container Storage Interface](https://kubernetes.io/docs/concepts/storage/volumes/#csi) (CSI, the
standard plug for storage drivers) and implements snapshots. On our cluster the type does not exist:

```text
error: the server doesn't have a resource type "volumesnapshots"
```

Where they are available, taking one is a short file:

```yaml
apiVersion: snapshot.storage.k8s.io/v1
kind: VolumeSnapshot
metadata:
  name: booking-before-upgrade
spec:
  volumeSnapshotClassName: your-snapshot-class
  source:
    persistentVolumeClaimName: booking-data
```

A snapshot is as good as the state of the disk at that second. For a busy database, that is what you
would find after pulling the power plug. It is also often kept in the same storage system as the
original, so it is a quick way back, not a complete backup.

**The data is on one node.** The volume says so itself:

```yaml
  nodeAffinity:
    required:
      nodeSelectorTerms:
      - matchExpressions:
        - key: kubernetes.io/hostname
          operator: In
          values:
          - worker
```

## When the node is lost

We wanted to see that last point for real. A StatefulSet of three Pods was running, and we recorded a
booking in `kiosk-0` on `worker2`. Then we stopped that node without any warning and watched.

| Time since the node stopped | What the cluster showed |
|---|---|
| 20 s | Node `Ready`, all Pods `Running` |
| 52 s | Node `NotReady`, all Pods still `Running` |
| 349 s | Pods on the lost node `Terminating` |
| About 8 minutes | Still `Terminating`, **no replacement** |

The five minutes in the middle are deliberate: Pods tolerate an unreachable node for 300 seconds by
default, so a short network fault does not move everything. The last line is the surprise. The control
plane cannot reach the machine, so it cannot know whether the old Pod has really stopped. A second
`kiosk-0` might mean two programs writing as the same member. A StatefulSet promises that this never
happens, so it waits. A Deployment does not make that promise and starts a replacement elsewhere.

Somebody has to confirm that the machine is gone. We did, by removing the node from the cluster:

```text
NAME      READY   STATUS
kiosk-0   0/1     Pending

0/2 nodes are available: 1 node(s) didn't match PersistentVolume's node affinity, 1 node(s) had
untolerated taint(s).
```

Now there is a new `kiosk-0`, and it has nowhere to go. Its data is a folder on a machine that no longer
exists. When we started the machine again, `kiosk-0` was running within seconds with its booking intact.
If the disk had been destroyed, no command could have brought it back.

So ask what a volume is tied to, before you need the answer:

| Storage | Survives a lost node? | Survives a lost zone? |
|---|---|---|
| `emptyDir` | No | No |
| Folder or disk inside the node | No, unless the machine returns | No |
| Network disk in one zone | Yes, it is attached to another node | No |
| Storage replicated across zones | Yes | Yes |

> For a node that you know is switched off, Kubernetes has a gentler procedure: taint it with
> `node.kubernetes.io/out-of-service`, and its Pods and volume attachments are released
> ([non-graceful node shutdown](https://kubernetes.io/docs/concepts/cluster-administration/node-shutdown/#non-graceful-node-shutdown),
> stable since 1.28). Only do it when you are certain that the machine is off.

## When the claim is deleted

The reclaim policy decides what follows. The default for created volumes is `Delete`: when the claim
goes, the volume goes, and the data with it. We looked at the folder on the node before and after, and
it was gone within seconds. No question is asked.

There is one safety catch. A claim that a Pod still uses is not removed yet. It becomes `Terminating`,
and the app carries on until the last Pod using it has gone.

With `Retain`, the data stays. You can switch an existing volume at any time, and for data you care
about you should do it before you need it:

```bash
PV=$(kubectl get pvc booking-data -o jsonpath='{.spec.volumeName}')
kubectl patch pv "$PV" -p '{"spec":{"persistentVolumeReclaimPolicy":"Retain"}}'
kubectl delete deployment booking
kubectl delete pvc booking-data
kubectl get pv
```

```text
CAPACITY   ACCESS MODES   RECLAIM POLICY   STATUS     CLAIM
100Mi      RWO            Retain           Released   lesson-09/booking-data
```

`Released` means that the data exists and nobody owns it. If you now create a claim with the same name,
you do **not** get it back. We tried: the new claim got a fresh, empty volume and the app answered `[]`.
The old volume still remembers the deleted claim. To rescue it, remove that memory and ask for this
volume by name:

```bash
kubectl patch pv "$PV" --type=json -p '[{"op":"remove","path":"/spec/claimRef"}]'
sed "s/^spec:/spec:\n  volumeName: $PV/" lessons/09-storage-stateful/manifests/claim.yaml | kubectl apply -f -
kubectl apply -f lessons/09-storage-stateful/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl exec client -- wget -qO- http://booking/bookings
```

Ana and Bilal are back. `Retain` has a cost as well: you now clean up by hand. When we deleted a retained PV, the
folder with its data was still on the node.

To make `Retain` the rule for new volumes, define a class with it:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: keep
provisioner: rancher.io/local-path
reclaimPolicy: Retain
volumeBindingMode: WaitForFirstConsumer
```

## Copies that are not interchangeable: StatefulSet

A Deployment treats its Pods as identical. They get random names, they start in any order, and they all
use the same claim. Some programs need the opposite. The members of a database cluster must know who is
who, find each other by name, and each keep their own files.

A **StatefulSet** gives every Pod a fixed number. [manifests/kiosks.yaml](manifests/kiosks.yaml) runs
three ticket kiosks:

```yaml
apiVersion: apps/v1
kind: StatefulSet
metadata:
  name: kiosk
spec:
  serviceName: kiosk          # the headless Service that gives the Pods their names
  replicas: 3
  # selector and template as in a Deployment
  volumeClaimTemplates:       # one claim per Pod, made from this
    - metadata:
        name: data
      spec:
        accessModes:
          - ReadWriteOnce
        resources:
          requests:
            storage: 100Mi
```

```bash
kubectl apply -f lessons/09-storage-stateful/manifests/kiosks.yaml
kubectl rollout status statefulset/kiosk
kubectl get pods,pvc
```

```text
NAME      READY   STATUS    AGE            NAME           STATUS   CAPACITY   AGE
kiosk-0   1/1     Running   18s            data-kiosk-0   Bound    100Mi      18s
kiosk-1   1/1     Running   12s            data-kiosk-1   Bound    100Mi      12s
kiosk-2   1/1     Running   6s             data-kiosk-2   Bound    100Mi      6s
```

(The two lists are printed side by side here.) The ages tell the story. `kiosk-1` was not created until
`kiosk-0` was **ready**, and `kiosk-2` waited for `kiosk-1`. The first member can prepare things that the
others rely on.

![Three kiosks behind a headless Service. Each Pod has a fixed name, a DNS name of its own and its own claim. When a Pod is replaced, the new one takes the same name and the same claim. No data flows between the claims.](images/stateful-identity.png)

### A name for each one

The Service has `clusterIP: None`. That makes it **headless**: there is no shared address, and DNS
answers with the Pods. Each Pod also gets a name of its own, `POD.SERVICE.NAMESPACE.svc.cluster.local`:

```bash
kubectl exec client -- nslookup kiosk.lesson-09.svc.cluster.local
kubectl exec client -- nslookup kiosk-1.kiosk.lesson-09.svc.cluster.local
```

```text
Name:   kiosk.lesson-09.svc.cluster.local
Address: 10.244.1.121
Name:   kiosk.lesson-09.svc.cluster.local
Address: 10.244.3.74
Name:   kiosk.lesson-09.svc.cluster.local
Address: 10.244.1.119

Name:   kiosk-1.kiosk.lesson-09.svc.cluster.local
Address: 10.244.3.74
```

If a Pod is replaced, its address changes and its name does not. Other members store the name.

### A StatefulSet does not copy your data

Book one customer at each kiosk, then ask each kiosk for its list:

```bash
for i in 0 1 2; do
  kubectl exec client -- wget -qO- --post-data= "http://kiosk-$i.kiosk:8080/bookings?name=customer-at-$i"
done
for i in 0 1 2; do kubectl exec client -- wget -qO- "http://kiosk-$i.kiosk:8080/bookings"; done
```

```text
[{"name":"customer-at-0", ...}]
[{"name":"customer-at-1", ...}]
[{"name":"customer-at-2", ...}]
```

Three healthy Pods, three different truths. Somebody who uses the shared name `kiosk` gets one of them, and perhaps
another one on the next visit. `replicas: 3` gave us three separate bookings lists, not one
list stored three times. A StatefulSet supplies stable names and disks. **Copying data between members is
the job of the software you run in it**, and our booking app has no such feature. This is the most common
wrong idea about StatefulSets.

### Changes happen in order

We deleted `kiosk-1`. The new Pod had the same name, a new address, and its old booking. Then we scaled
to one and back to three. The Pods left in reverse order, `kiosk-2` first, but all three claims stayed,
and when `kiosk-2` returned it still knew `customer-at-2`.

Claims are kept on purpose: losing data by scaling down would be a cruel surprise. It also means that
forgotten claims cost money. The field `persistentVolumeClaimRetentionPolicy` (stable since 1.32) can
delete them for you.

An update also goes one Pod at a time, from the highest number to the lowest, and waits for each to be
ready. We recorded it when changing the image to `v2`: `kiosk-2`, then `kiosk-1`, then `kiosk-0`. With
`partition: 2` in the update strategy, only Pods numbered 2 and above are updated, which gives you a
trial on one member.

> **For experts:** the order can be relaxed. `podManagementPolicy: Parallel` starts and stops all Pods at once when
> you scale. `rollingUpdate.maxUnavailable` updates several Pods at a time (beta, on by default since 1.37). The
> update strategy `Recreate` stops all Pods before it starts new ones (beta, on by default in 1.38). All three give up
> an order that some databases need, so read their documentation first.

### The rollback that does nothing

Here the order bites. We set an image that does not exist, waited, and then went back to the good one:

```text
statefulset.apps/kiosk image updated          <- the bad image
kiosk-2   0/1     ErrImagePull   0          11s

statefulset.apps/kiosk image updated          <- back to the good image, 25 seconds later:
kiosk-2   0/1     ErrImagePull   0          36s
```

The definition was correct again and the Pod was still broken. The StatefulSet waits for `kiosk-2` to
become ready before it touches anything, and with a wrong image that will never happen. This is a
[documented limitation](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/#forced-rollback).
You break the circle by hand:

```bash
kubectl delete pod kiosk-2
```

Two seconds later the new `kiosk-2` was running the good image. A Deployment does not have this problem,
so if you know lesson 04 well, this one catches you.

## A real database, and whether you should

[manifests/postgres.yaml](manifests/postgres.yaml) runs one PostgreSQL server for the fares. The file contains a
Secret with an invented password, so that the example works at once. That is for this course only: a real one never
belongs in a file that you commit (lesson 06). The parts worth reading:

```yaml
      terminationGracePeriodSeconds: 60          # time to close files properly
      containers:
        - name: postgres
          image: public.ecr.aws/docker/library/postgres:18.7-alpine
          readinessProbe:
            exec:
              command: ["pg_isready", "-U", "postgres", "-h", "127.0.0.1"]
          volumeMounts:
            - name: data
              mountPath: /var/lib/postgresql     # since version 18; older images use .../data
  volumeClaimTemplates:
    - metadata:
        name: data
      spec:
        accessModes:
          - ReadWriteOncePod                     # never two servers on these files
```

```bash
kubectl apply -f lessons/09-storage-stateful/manifests/postgres.yaml
kubectl rollout status statefulset/ledger
kubectl exec ledger-0 -- psql -U postgres -c "create table fares (route text, pence int)"
kubectl exec ledger-0 -- psql -U postgres -c "insert into fares values ('Harbour to Island', 1250)"
kubectl delete pod ledger-0
kubectl rollout status statefulset/ledger
kubectl exec ledger-0 -- psql -U postgres -Atc "select * from fares"
```

```text
Harbour to Island|1250
```

This looks finished. It is a database server, not a database service. Compare:

| What you need | Does this StatefulSet give it? |
|---|---|
| Restart after a crash | Yes |
| Keep data when the Pod is replaced | Yes |
| Keep working when the node is lost | No, one copy on one node |
| Copies on other nodes with automatic failover | No |
| Backups, and restoring to 10 o'clock this morning | No |
| Safe upgrade to a new major version | No |

Changing `replicas` to 3 fixes none of it. You would have three unrelated empty databases.

A small thing we tripped over shows how a database differs from a stateless app. We changed the password
in the Secret and restarted the Pod. The new password was refused and the old one still worked:

```text
FATAL:  password authentication failed for user "postgres"
```

The image uses that variable only when the data folder is empty. After that, the password lives **in the
data**. Configuration that is copied into storage does not follow your YAML any more.

So here is honest advice:

1. **If your cloud sells a managed database, use it** for anything important. You buy the last four rows
   of the table. The app in the cluster does not care where the database is.
2. **If it must run in the cluster, use an operator**, a program that knows how to run that database:
   copies, failover, backups (lesson 22 explains operators). Practise the restore, and give it storage
   that survives a node.
3. **A plain StatefulSet is fine** for development, for tests, and for data you can rebuild.

## Design guidance

- **Decide per folder** what happens to it when the Pod, the node or the zone goes. If you cannot answer,
  treat it as `emptyDir`.
- **Keep apps stateless** where you can and push the state into few, well-kept places.
- **Prefer `ReadWriteOncePod`** when there must be one writer, if your storage driver supports it.
- **Use `WaitForFirstConsumer`** for storage that belongs to a node or a zone.
- **Use `Retain`** for data you cannot recreate, and give somebody the job of cleaning up.
- **Back up to another system and test the restore.** Replication copies mistakes as fast as it copies
  data.
- **Do not reach for a StatefulSet only because there is a disk.** One Pod with one claim works well as a
  Deployment with `Recreate`. Choose a StatefulSet when Pods need their own names or their own claims.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Data is gone after each release | The folder is an `emptyDir`, or no volume at all | Use a claim |
| Claim `Pending`, `waiting for first consumer` | Normal: no Pod uses it yet | Start the Pod |
| Claim `Pending`, `storageclass ... not found` | Wrong class name, or no default class | `kubectl get storageclass` |
| Pod `Pending`, `didn't match PersistentVolume's node affinity` | The volume is on a node that is full, closed or gone | Bring the node back, or restore from a backup |
| Pods give different answers | Several copies, each with its own data or its own memory of a shared file | One writer, or software that replicates |
| Claim stuck in `Terminating` | A Pod still uses it | Remove the Pod first |
| A new claim is empty although the PV was kept | A `Released` volume does not bind again by itself | Remove `claimRef` and set `volumeName` |
| A StatefulSet stays broken after you fixed it | It waits for the broken Pod | Delete that Pod |

## Break it, then fix it

```bash
kubectl apply -f lessons/09-storage-stateful/manifests/broken.yaml
kubectl get pods,pvc -l app=lockers
```

`lockers-0` stays `Pending`. Find the reason, correct the file and get both Pods running. The first
correction you try will be refused, and the second will not be enough.

<details>
<summary>Hint</summary>

Describe the claim, not only the Pod. When you apply the corrected file, read which field the error
mentions. Then look at what is still there after you delete the StatefulSet.

</details>

<details>
<summary>Solution</summary>

`kubectl describe pvc data-lockers-0` says `storageclass.storage.k8s.io "fast" not found`. Change `fast`
to `standard`. Applying that fails, because the claim templates of a StatefulSet cannot be changed:
`spec.volumeClaimTemplates: Invalid value: null: field is immutable`.

Deleting the StatefulSet and applying again is not enough either. The old claim `data-lockers-0` was
kept, it still asks for `fast`, and the new Pod takes it because the name matches. So remove both:

```bash
kubectl delete statefulset lockers
kubectl delete pvc data-lockers-0
sed 's/storageClassName: fast/storageClassName: standard/' lessons/09-storage-stateful/manifests/broken.yaml |
  kubectl apply -f -
kubectl rollout status statefulset/lockers
```

This is safe only because the claim never had a volume. With real data, deleting the claim is how you
lose it.

</details>

## The story so far

Bookings now survive a crash, a new release and a replaced Pod, and the fares have a small database. What
is still missing is storage that survives a lost node, and a backup. Lesson 24 uses cloud disks for the
first. Next, lesson 10 looks at work that does not run for ever: jobs, schedules and one Pod per node.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| `emptyDir` | Fast, simple, cleans itself up | Gone with the Pod |
| Local disk behind a claim | Very fast | The Pod is tied to one node, and so is the data |
| Network disk | Follows the Pod to another node | Slower, costs money, usually one zone |
| Shared file system (RWX) | Many nodes read and write | Slower still, and the app must handle several writers |
| `Retain` | Nobody deletes data by accident | Manual cleaning, and disks you pay for and forgot |
| StatefulSet | Stable names, one disk each, ordered changes | Slower rollouts, manual repair when one is stuck |
| Managed database | Backups and failover done by somebody else | A bill, and less control |

## Check yourself

**1. A container crashes and restarts. The Pod uses an `emptyDir`. Is the data still there? And after a new release?**

<details>
<summary>Answer</summary>

After a crash, yes, because the Pod is the same. After a release, no, because a new Pod gets a new empty
folder.

</details>

**2. Two Pods use the same `ReadWriteOnce` claim and both are running. Is that a bug?**

<details>
<summary>Answer</summary>

No. The mode allows one node, and both Pods are on it. If only one Pod may ever use the volume, ask for
`ReadWriteOncePod`.

</details>

**3. You set `replicas: 3` on a PostgreSQL StatefulSet. What do you have?**

<details>
<summary>Answer</summary>

Three separate, unrelated databases, each with its own claim. Replication must be set up in PostgreSQL,
which is what an operator does for you.

</details>

**4. A colleague deletes a claim by mistake. The app still works. How much time do you have?**

<details>
<summary>Answer</summary>

Until the last Pod that uses it is gone. The claim is `Terminating`. Set the volume's reclaim policy to
`Retain` right now. When the claim is gone, clear `claimRef` on the volume and make a new claim that
names the volume.

</details>

**5. A node dies. The StatefulSet Pod on it stays `Terminating` and no new one appears. Why is that reasonable?**

<details>
<summary>Answer</summary>

The cluster cannot tell a dead machine from an unreachable one. If the old Pod is still running, a second
one with the same identity could corrupt data. Somebody must confirm that the machine is gone.

</details>

**6. Why is a snapshot in the same storage system not a full backup?**

<details>
<summary>Answer</summary>

It shares the fate of that system and of the account that owns it. A backup is somewhere else, and you
have restored it at least once.

</details>

## Key points

- `emptyDir` lives as long as the Pod. A claim lives until you delete it.
- You write the claim, the class decides what kind of storage you get.
- `ReadWriteOnce` means one node. `ReadWriteOncePod` means one Pod.
- With `Delete`, removing the claim removes the data. `Retain` keeps it, and the clean-up is yours.
- Node-local data is as safe as that one node.
- A StatefulSet gives names, order and disks. It does not replicate anything.
- For an important database, prefer a managed service, then an operator, then a plain StatefulSet.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-09
kubectl get pv
```

If a volume from the `Retain` section is still listed as `Released`, delete it with
`kubectl delete pv NAME`.

To check everything in this lesson automatically: `bash lessons/09-storage-stateful/verify.sh`

## Read more

- [Persistent volumes](https://kubernetes.io/docs/concepts/storage/persistent-volumes/)
- [Storage classes](https://kubernetes.io/docs/concepts/storage/storage-classes/)
- [StatefulSets](https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/)
- [Volume snapshots](https://kubernetes.io/docs/concepts/storage/volume-snapshots/)
