# Capstone: run the booking service properly

[Course home](../README.md) | [Glossary](../GLOSSARY.md)

**Time:** 3 to 5 hours | **Runs on:** the course cluster | **You need:** lessons 03 to 10, 12, 14 to 16 and 21

The ferry company hands you its booking service and asks you to run it. They have written down what
they need. Nobody will read your YAML: a script puts your files on a live cluster, causes the same
trouble a normal month would, and watches what happens.

That is deliberate. A manifest can look right and still drop requests during a release. What counts is
what the service does.

## The brief

| The company says | What the script does |
|---|---|
| "We follow the strictest security level." | Sets the `restricted` Pod security level, then starts your app |
| "One broken machine must not stop bookings." | Looks at which nodes your Pods run on |
| "We need to plan capacity." | Reads the CPU and memory every container asks for |
| "The app never calls the Kubernetes API." | Looks for an API token in your Pods |
| "Only approved clients may connect." | Calls `booking` and `ledger` from an approved Pod and from a stranger |
| "Sometimes a copy needs a moment." | Makes one copy report that it is not ready |
| "Sometimes a copy freezes." | Makes one copy stop answering its health check |
| "We release during the day." | Updates to `v2` while a client keeps sending requests |
| "Once we released something broken." | Releases an image that does not exist |
| "Machines get maintenance." | Tries to evict every copy at the same moment |
| "Bookings must not disappear." | Saves a booking, deletes the Pod, looks for the booking |
| "A batch runs every night at half past two." | Starts tonight's batch now |

## What to deliver

Use these names, because the script looks for them:

| Object | Name | Labels on its Pods | Notes |
|---|---|---|---|
| Deployment and Service | `booking` | `app: booking` | Image `ferry/booking:v1`. Service port 80, container port 8080 |
| StatefulSet and Service | `ledger` | `app: ledger` | Same image. Service port 80, container port 8080, not headless. It writes bookings to the folder named in `DATA_DIR` |
| CronJob | `nightly` | your choice | Same image, with the argument `worker` |

Approved clients carry the label `access: booking`. Do not put a namespace in your files.

The app answers `/readyz` when it can take requests and `/healthz` when it is alive. It runs as user
10001 and writes nowhere except `DATA_DIR`.

## How to start

1. Copy the starter and grade it. It fails everything, and the first failure tells you why.

   ```bash
   cp -r capstone/starter capstone/mine
   bash capstone/check.sh mine
   ```

2. Fix one failure at a time, from the top. The first check blocks most of the others: until your
   Pods start, nothing else can work.
3. Add `ledger`, then `nightly`, then the network rules. Network rules come last because a mistake
   there looks like every other problem.
4. Grade again after each change. A run takes one to two minutes once your Pods start, and longer
   while they do not.

To look around while you work, apply your files to a namespace of your own:

```bash
kubectl create namespace mine
kubectl -n mine apply -f capstone/mine
kubectl -n mine get pods
```

The script uses its own namespace, `capstone-check`, and removes it at the end.

## If you are stuck

Try the hint before the lesson, and the lesson before the solution.

<details>
<summary>No Pods appear at all</summary>

Ask the ReplicaSet, not the Deployment: `kubectl -n mine describe replicaset`. In your own namespace,
first set the same level as the script:
`kubectl label namespace mine pod-security.kubernetes.io/enforce=restricted`.
See [lesson 15](../lessons/15-pod-security-supply-chain/README.md).
</details>

<details>
<summary>The ledger starts and then fails, or cannot save a booking</summary>

Check that `DATA_DIR` and the place where the volume is mounted are the same folder. The app is not root,
so on many storage systems it also needs the setting that gives a volume's files to a group. This
practice cluster happens to work without it. See [lesson 09](../lessons/09-storage-stateful/README.md).
</details>

<details>
<summary>The update drops a handful of requests</summary>

A Pod that is told to stop can still receive requests for a moment, because the news travels
separately to every node. See [lesson 04](../lessons/04-deployments/README.md).
</details>

<details>
<summary>The approved client cannot connect either</summary>

A policy that denies everything also denies approved clients until a second policy allows them. The
port in a policy is the Pod's port, not the Service's.
See [lesson 16](../lessons/16-network-policy/README.md).
</details>

<details>
<summary>Maintenance can remove no Pods, or all of them</summary>

A budget equal to your number of copies blocks every drain. No budget allows all of them to go. See
[lesson 21](../lessons/21-upgrades-maintenance/README.md).
</details>

## You are done when

- `bash capstone/check.sh mine` reports 12 passed, 0 failed, twice in a row.
- For each setting you added, you can say which line of the brief it answers. If you cannot, remove it
  and grade again.
- You have compared your files with the [reference solution](solution/). It is one good answer, not
  the only one:

  ```bash
  bash capstone/check.sh solution
  ```

## What the script cannot tell you

It was tested by breaking the solution in seventeen ways, one at a time, and each fault failed the check
meant for it. It still has limits. It runs for minutes, not months. It sends light traffic from one
client. It deletes a Pod, but never a whole node or a disk. The ledger is a single copy, so it is
unavailable for a few seconds while it restarts, and its volume lives on one node of a practice
cluster. A real booking system would use a replicated database with tested backups.

## Where to go next

- **Package it.** Turn your files into a base with a test and a production overlay
  ([lesson 19](../lessons/19-helm-kustomize/README.md)), then let Git deploy them
  ([lesson 20](../lessons/20-gitops/README.md)).
- **Watch it.** Decide which two signals would wake you up
  ([lesson 17](../lessons/17-observability/README.md)).
- **Add a check.** Write one for something your own team cares about. `check.sh` is short and every
  check is one small function.
- **Do it at work.** Take one service you own and answer the brief for it, line by line.
