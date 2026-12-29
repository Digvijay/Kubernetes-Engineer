# 22. CRDs, operators and policy: extend the platform

[Previous: Upgrades and maintenance](../21-upgrades-maintenance/README.md) | [Course home](../../README.md) | [Next: AI workloads](../23-ai-workloads/README.md)

**Time:** 90 to 120 minutes | **Runs on:** the course cluster | **You need:** lessons 04, 05 and 14

**After this lesson you can** add your own type of object to Kubernetes, read and judge a controller that
acts on it, clean up a deletion that never finishes, refuse unwanted objects with a policy, and decide
when none of this is worth building.

## In plain words

A sports league runs on a rulebook. It says what a match is: two teams, a pitch, a date. One season the
clubs want something new, a charity tournament. The league does not hire a new organisation. It adds a page
to the rulebook that says what a tournament entry must contain, and entries with a missing or silly value
are sent back at the desk.

A page in a book does not book pitches, though. For that there is a fixtures secretary, who keeps reading
the entries, compares them with what is arranged, and arranges whatever is missing. If a pitch falls
through, the secretary notices on the next round and books another.

And before any match, an official checks the team sheet against the league's rules. A team with an
unregistered player does not get onto the pitch, however good its plans were.

Kubernetes lets you add all three: a new page, a secretary who acts on it, and an official at the gate.

## Words you will meet

| Word | Meaning |
|---|---|
| CustomResourceDefinition (CRD) | An object that teaches the Kubernetes API a new type |
| Custom resource | One object of such a type |
| CEL | Common Expression Language, a small language for one-line checks inside Kubernetes |
| Controller | A program that keeps comparing objects with reality and corrects the difference |
| Operator | A controller plus its custom types, written to run one particular kind of application |
| Owner reference | A note on an object that says which object it belongs to, so it is deleted together with it |
| Finalizer | A name on an object that means "do not remove this yet, I still have to clean up" |
| Admission | The last checks on a request before the API server stores it |
| Admission policy | A CEL rule that refuses or changes objects during admission |
| Webhook | An HTTP server of your own that the API server asks for a decision |

## The problem

The ferry company now runs a booking service for each route. For every route somebody copies a Deployment
and a Service, changes four names, sets the number of boats, and adds a line to a shared timetable. The
third copy has a selector that matches the second route. When a route is closed, its timetable line stays
for weeks.

Lesson 19 reduced the copying with templates. A template is applied once, though, and then nobody watches.
What the company wants to say is this, and nothing more:

```yaml
apiVersion: ferry.example/v1
kind: FerryRoute
metadata:
  name: harbour-island
spec:
  from: Harbour
  to: Island
  boats: 2
  sailingsPerDay: 18
```

Kubernetes does not know what a `FerryRoute` is:

```text
Error from server (NotFound): Unable to list "ferry.example/v1, Resource=ferryroutes": 404 page not found
```

## How it works: teach the API a new type

Everything you have used so far, `Pod`, `Service`, `Deployment`, is a type stored by the API server. The
server gives every type the same treatment: storage, permissions, watching, `kubectl` support. A
**CustomResourceDefinition** adds yours to that list. CRDs are a stable feature. The interesting part of
[manifests/crd.yaml](manifests/crd.yaml) is the schema:

```yaml
spec:
  type: object
  required: [from, to]
  x-kubernetes-validations:
    - rule: self.from != self.to
      message: a route needs two different ports
    - rule: self.sailingsPerDay <= self.boats * 12
      message: one boat can make at most 12 sailings a day
  properties:
    from:
      type: string
      x-kubernetes-validations:
        - rule: self == oldSelf
          message: the ports of a route cannot change, create a new route
    boats:
      type: integer
      minimum: 1
      maximum: 5
      default: 1
```

There are three layers here. Types and limits (`minimum`, `required`) check one field. Defaults fill in what
the author left out. The **CEL** rules check what a plain schema cannot: two fields against each other, or
the new value against the old one (`oldSelf`).

```bash
kubectl create namespace lesson-22
kubectl config set-context --current --namespace lesson-22
kubectl apply -f lessons/22-crds-operators-policy/manifests/crd.yaml
kubectl api-resources --api-group=ferry.example
kubectl apply -f lessons/22-crds-operators-policy/manifests/route.yaml
kubectl get ferryroutes
```

```text
NAME          SHORTNAMES   APIVERSION         NAMESPACED   KIND
ferryroutes   fr           ferry.example/v1   true         FerryRoute

NAME             FROM      TO       BOATS   READY   AGE
harbour-island   Harbour   Island   2               0s
```

`kubectl get`, `explain`, `describe`, RBAC and `kubectl apply` all work on the new type, and we wrote no
code. Bad objects are refused, with your own words:

```text
The FerryRoute "loop" is invalid:
* spec: Invalid value: a route needs two different ports
* spec: Invalid value: one boat can make at most 12 sailings a day
```

```text
strict decoding error: unknown field "spec.baots"
```

Now look at the result of all this: `kubectl get deployments` says `No resources found`. The `READY` column
is empty. **A custom resource is only data.** The rulebook has a new page, and nobody acts on it.

## A controller you can read in one sitting

A controller is an ordinary program that talks to the API server. Most are written in Go with a library
called controller-runtime. Ours is about a hundred lines of shell, so that every step is visible:
[controller/controller.sh](controller/controller.sh). It is for learning. The section on design guidance
lists what a real one adds.

For each route it keeps one Deployment, one Service, and one line in a ConfigMap called `timetable` that all
routes share.

![The reconcile loop. Three triggers, a changed route, a changed Deployment and a 30 second timer, only say which route to look at. The controller then reads the route, applies the Deployment, Service and timetable line, and writes the status. For a route that is being deleted it removes the timetable line and then its finalizer.](images/reconcile-loop.png)

```bash
docker build -t ferry/route-controller:v1 lessons/22-crds-operators-policy/controller
kind load docker-image --name ferry ferry/route-controller:v1
kubectl apply -f lessons/22-crds-operators-policy/manifests/controller.yaml
kubectl wait --for=condition=Ready ferryroute/harbour-island --timeout=120s
kubectl get ferryroute,deployment,service
```

```text
NAME                                      FROM      TO       BOATS   READY   AGE
ferryroute.ferry.example/harbour-island   Harbour   Island   2       True    18s

NAME                             READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/harbour-island   2/2     2            2           10s

NAME                     TYPE        CLUSTER-IP      EXTERNAL-IP   PORT(S)   AGE
service/harbour-island   ClusterIP   10.96.181.230   <none>        80/TCP    10s
```

The route existed before the controller did, and was still picked up. That is the first of six ideas that
make a controller trustworthy. The rest of this section takes them one at a time.

### 1. Reconcile a state, do not react to an event

The heart of the program is one function, `reconcile NAMESPACE NAME`. Note what is missing from its
arguments: what happened. An event is only a hint to go and look. The function reads the route as it is
**now**, works out what should exist, and makes it so.

A program that reacted to events ("a route was created, so create a Deployment") would break as soon as it
missed one, for example while it was restarting. We stopped the controller, created a second route, and
started it again. The new route was ready four seconds later, because the loop never depended on having seen the creation.

### 2. Be safe to run again

If any hint may trigger a full pass, most passes will find nothing to do. They must then change nothing.
This is **idempotence**. Our controller gets it from server-side apply: it sends the complete desired object,
and the API server changes only what differs. We noted the version number of each object, restarted the
controller so that it went through every route again, and compared: nothing had changed.

### 3. Repair drift, and know how fast

```bash
kubectl scale deployment harbour-island --replicas=0
sleep 5
kubectl get deployment harbour-island
```

```text
NAME             READY   UP-TO-DATE   AVAILABLE   AGE
harbour-island   2/2     2            2           2m12s
```

A few seconds later the two Pods were back, because the controller watches its Deployments. It does **not**
watch its Services. When we deleted the Service at a quiet moment, it took 16 seconds to return: that was
the 30 second timer. The timer is the safety net for whatever the watches do not cover, and the reason a
controller should have both.

### 4. Own what you create

```yaml
ownerReferences:
  - apiVersion: ferry.example/v1
    kind: FerryRoute
    name: harbour-island
    controller: true
    blockOwnerDeletion: true
```

Every child carries this note. When the route is gone, Kubernetes itself deletes the Deployment and the
Service, which is called garbage collection. The controller contains no code for that at all.

### 5. Report in the status

The `spec` is what the user wants, and belongs to the user. The `status` is what is true, and belongs to the
controller. The CRD gives the status its own endpoint (`subresources: status`), so writing one can never
overwrite the other, and RBAC can separate the two:

```json
{
  "conditions": [
    {
      "type": "Ready",
      "status": "True",
      "reason": "AllBoatsReady",
      "message": "2 of 2 boats ready",
      "observedGeneration": 1,
      "lastTransitionTime": "2026-12-29T12:26:35Z"
    }
  ],
  "observedGeneration": 1,
  "readyBoats": 2
}
```

`observedGeneration` tells a reader which version of the spec this report is about. If it is lower than
`metadata.generation`, the controller has not caught up yet. Because we follow the usual shape of
conditions, standard tools work: `kubectl wait --for=condition=Ready ferryroute/harbour-island`. The CRD also
declares a `scale` endpoint, so `kubectl scale ferryroute harbour-island --replicas=3` works. (A
HorizontalPodAutoscaler can use that endpoint too, once it also names a `labelSelectorPath`.)

### 6. Clean up what Kubernetes cannot

The timetable is one object shared by all routes. No owner reference can say "delete one line of it". The
same is true for anything outside the cluster, such as a DNS record or a storage bucket. For that there is
the **finalizer**: a name the controller puts on the route before creating anything.

```yaml
metadata:
  finalizers:
    - ferry.example/timetable
```

Deleting an object that has a finalizer does not remove it. The API server only writes a
`deletionTimestamp`. The controller sees that, removes the timetable line, then removes its finalizer, and
only then does the object go:

```text
12:26:43 lesson-22/harbour-island: removed from the timetable, deletion may continue
```

The order matters twice. The finalizer goes on *before* the first side effect, and comes off *after* the
clean-up. In any other order a crash at the wrong moment leaves rubbish behind.

## The namespace that would not go away

What if the controller is not there to remove its finalizer? We stopped it and deleted the namespace:

```bash
kubectl -n ferry-operator scale deployment route-controller --replicas=0
kubectl -n ferry-operator wait --for=delete pod -l app=route-controller --timeout=60s
kubectl delete namespace lesson-22 --wait=false
sleep 20
kubectl get namespace lesson-22
kubectl get namespace lesson-22 -o json | jq -r '.status.conditions[] | select(.status=="True") | .message'
```

```text
NAME        STATUS        AGE
lesson-22   Terminating   3m21s

Some resources are remaining: ferryroutes.ferry.example has 1 resource instances
Some content in the namespace has finalizers remaining: ferry.example/timetable in 1 resource instances
```

This would have stayed so for ever. It is one of the most common "Kubernetes is stuck" questions, and the
cause is nearly always this one: somebody uninstalled an operator before deleting its objects. The message
even names the finalizer.

There are two ways out. The good one is to bring the controller back: when we did, the namespace was gone 11
seconds later. The other is to remove the finalizer by hand:

```bash
kubectl patch ferryroute harbour-island --type=merge -p '{"metadata":{"finalizers":null}}'
```

That works at once, and it is a promise that *you* will do the clean-up. We checked the shared timetable
afterwards. The line for the deleted route was still there:

```bash
kubectl -n ferry-operator get configmap timetable -o jsonpath='{.data}'
```

```text
{"lesson-22.harbour-island":"Harbour to Island, 18 sailings a day"}
```

Keep the promise, then put everything back for the rest of the lesson: remove the line, start the controller,
and create the namespace and the route again.

```bash
kubectl -n ferry-operator patch configmap timetable --type=merge -p '{"data":{"lesson-22.harbour-island":null}}'
kubectl -n ferry-operator scale deployment route-controller --replicas=1
kubectl wait --for=delete namespace/lesson-22 --timeout=60s
kubectl create namespace lesson-22
kubectl apply -f lessons/22-crds-operators-policy/manifests/route.yaml
kubectl wait --for=condition=Ready ferryroute/harbour-island --timeout=120s
```

## A controller that wakes itself up

Our controller changes `lastTransitionTime` only when the answer changes. That line of code looks fussy. We
removed the condition, so that every pass wrote the current time, and counted passes for one minute with
nothing happening in the cluster:

| Version | Passes in 60 seconds | Resource version of the route |
|---|---|---|
| As in this lesson | 1 | 5084, then 5084 |
| Always writes the time | 27 | 5267, then 5372 |

Each pass changed the route, each change was an event, and each event started a pass. Nothing looked wrong from
the outside: the route was ready and the log said `reconciled`. With a thousand routes it is a constant load on
the API server. So look for it: the resource version of an idle object must not move.

## Two versions of one type

Sooner or later a field needs a better name. A CRD can serve several versions at once, and stores exactly
one of them (`storage: true`). The API server converts between them when a client asks for another. With the
default setting, `conversion: strategy: None`, that conversion changes `apiVersion` and nothing else.

[manifests/two-versions.yaml](manifests/two-versions.yaml) defines a `Pier` whose `v1beta1` has `slots` and
whose `v1` renamed it to `berths`. Apply an old file with `slots: 4`, then read it back in both versions:

```bash
kubectl apply -f lessons/22-crds-operators-policy/manifests/two-versions.yaml
kubectl wait --for=condition=Established crd/piers.ferry.example
sleep 3
kubectl apply -f lessons/22-crds-operators-policy/manifests/old-pier.yaml
kubectl get piers.v1beta1.ferry.example north -o jsonpath='v1beta1: {.spec}{"\n"}'
kubectl get piers.v1.ferry.example north -o jsonpath='v1: {.spec}{"\n"}'
```

```text
Warning: ferry.example/v1beta1 Pier is deprecated; use ferry.example/v1 Pier
pier.ferry.example/north created

v1beta1: {}
v1: {}
```

The value is gone. The server accepted `slots`, converted the object to `v1` for storage, found a field that
`v1` does not know, and dropped it. The user saw a friendly `created`.

So choose one of these:

- **Only add.** New optional fields need no conversion. This is the cheapest rule, and enough for years.
- **Rename properly.** Set `strategy: Webhook` and run a small server that translates in both directions
  without losing anything. It is then needed for every read of the old version, so it must be highly
  available.

When you retire a version, existing objects still sit in etcd in the old form. `status.storedVersions` on
the CRD lists the forms that may still be there. Rewrite the objects, then remove the old version from that
list, then from the CRD.

## An official at the gate

RBAC (lesson 14) decides *who* may create a Pod. It cannot say *what kind of* Pod. That is the job of
**admission**, the checks between permission and storage:

![A request passes authentication and RBAC, then mutating policies and webhooks, then schema validation, then validating policies and webhooks, and is stored in etcd. A refusal at any gate returns an error to the caller. Policies run inside the API server, webhooks are calls to a server of your own.](images/admission-path.png)

Pod Security (lesson 15) and quotas (lesson 08) are built-in checks of this kind. For your own rules there are two **admission policies**, written in CEL and run inside the API server:

| Kind | Does | Status |
|---|---|---|
| `ValidatingAdmissionPolicy` | Accepts, refuses or warns | Stable since v1.30 |
| `MutatingAdmissionPolicy` | Changes the object on its way in | Stable since v1.36 |

Both need a second object, a **binding**, that says where the policy applies. A policy without a binding does
nothing.

### Refuse images that are not pinned

Lesson 04 advised you to pin image versions. Advice is forgotten, so
[manifests/image-policy.yaml](manifests/image-policy.yaml) turns it into a rule:

```yaml
matchConstraints:
  resourceRules:
    - apiGroups: [""]
      apiVersions: [v1]
      operations: [CREATE, UPDATE]
      resources: [pods, pods/ephemeralcontainers, pods/dynamic]
variables:
  - name: unpinned
    expression: >-
      variables.containers
        .filter(c, !c.image.contains('@sha256:')
          && (!c.image.matches(':[^/]+$') || c.image.endsWith(':latest')))
        .map(c, c.image)
validations:
  - expression: size(variables.unpinned) == 0
    messageExpression: >-
      'pin these images to a version or a digest: ' + variables.unpinned.join(', ')
```

The odd pattern `:[^/]+$` means "a colon with no slash after it". Without that care,
`localhost:5000/booking` would pass, because the colon of the port looks like a tag. The binding limits the
rule to namespaces with a label, which is also how you introduce a policy safely: one namespace at a time.

```bash
kubectl label namespace lesson-22 ferry.example/images=pinned team=harbour
kubectl apply -f lessons/22-crds-operators-policy/manifests/image-policy.yaml
sleep 5      # the API server needs a moment to notice a new policy
kubectl run bell --image=ferry/booking
kubectl run bell --image=ferry/booking:v1
```

```text
The pods "bell" is invalid: : ValidatingAdmissionPolicy 'pinned-images.ferry.example' with binding
'pinned-images.ferry.example' denied request: pin these images to a version or a digest: ferry/booking

pod/bell created
```

Three details decide whether such a rule really holds:

- **Cover updates.** The image of a running Pod can be changed. With only `CREATE`, `kubectl set image pod/bell`
  walks around the rule. Ephemeral containers (lesson 18) and the alpha `pods/dynamic` of v1.38 (lesson 23)
  are further ways in, and each is a resource of its own.
- **Existing Pods stay.** A policy looks at requests, not at what already runs.
- **People create Deployments, not Pods.** This one deserves an example. With a rule on Pods alone,
  `kubectl create deployment sloppy --image=ferry/booking` reports `created`, and then:

```text
NAME     READY   UP-TO-DATE   AVAILABLE   AGE
sloppy   0/1     0            0           3s
```

There is not even a failing Pod to look at. The refusal went to the ReplicaSet controller, which had asked
for the Pod, and appears only in the conditions and events of the Deployment. So the file contains a second
policy for Deployments with `validationActions: [Warn]`. It tells the author at once, while the rule on Pods
gives the protection:

```bash
kubectl create deployment sloppy --image=ferry/booking
```

```text
Warning: Validation failed for ValidatingAdmissionPolicy 'pinned-images-early.ferry.example' ...
this template uses an unpinned image, so its Pods will be rejected
```

### Fill in what people forget

[manifests/team-label.yaml](manifests/team-label.yaml) copies the `team` label of a namespace to every new
Pod that has none, which is handy for cost reports:

```yaml
mutations:
  - patchType: ApplyConfiguration
    applyConfiguration:
      expression: >-
        Object{metadata: Object.metadata{
          labels: {'team': namespaceObject.metadata.labels['team']}}}
```

```bash
kubectl apply -f lessons/22-crds-operators-policy/manifests/team-label.yaml
sleep 5
kubectl run bell-2 --image=ferry/booking:v1
kubectl get pod bell-2 --show-labels
```

```text
NAME     READY   STATUS              RESTARTS   AGE   LABELS
bell-2   0/1     ContainerCreating   0          0s    run=bell-2,team=harbour
```

Use this sparingly. After a mutation, what runs is no longer what the file says. Prefer refusing with a clear
message over silently correcting.

### When a rule needs a program: webhooks

CEL sees one object, its old version, its namespace and one parameter object. If a decision needs more, for
example "has this image been scanned?", you run a **webhook**. The price is a network call inside every
matching request. We registered one in [manifests/webhook-down.yaml](manifests/webhook-down.yaml) whose server
does not exist, and one whose address never answers, with a time limit of five seconds:

| Server | `failurePolicy` | Creating a Pod |
|---|---|---|
| Service missing | `Fail` | Refused: `failed calling webhook ... service "absent" not found` |
| Service missing | `Ignore` | Created in 0.3 s, without any check |
| Never answers | `Fail` | Refused after 5.1 s |
| Never answers | `Ignore` | Created after 5.1 s, without any check |
| No webhook | | Created in 0.09 s |

There is no comfortable setting. `Fail` means that when your webhook is down, nobody can create Pods, and
that includes the Pods of the webhook itself if its own namespace is not exempt. `Ignore` means that when it
is down, there is no rule. This is the strongest argument for admission policies: they run in the API server
and cannot be down on their own.

If you do run a webhook: exempt `kube-system` and its own namespace, run several replicas, and set a short
`timeoutSeconds` (the default is 10). Also accept connections only from the API server. In v1.38 there is an
alpha feature that lets the API server prove its identity to webhooks with a short-lived token.

## Design guidance

**Climb this ladder one step at a time, and stop as soon as it is enough.**

1. A template (Helm or Kustomize, lesson 19) when you only need to create similar objects.
2. An admission policy when you only need to refuse or complete objects.
3. An existing operator when somebody maintains one for your database or message queue.
4. A CRD with your own controller when something must keep watching after the installation.

**Write an operator when** running the application needs knowledge applied again and again: promoting a
replica, taking a backup before an upgrade, creating a DNS record for each customer. **Do not write one** when
`kubectl apply` would do. An operator is a service with cluster-wide permissions that you now patch, monitor
and upgrade for years. Every CRD is also an API with users, and changing an API is slow.

**If you write one,** use controller-runtime with Kubebuilder or the Operator SDK. It gives you what our
script lacks:

- a local cache, so a pass does not start several `kubectl` processes,
- a queue that merges hints for the same object, and waits longer after each failure,
- several workers in parallel, and leader election, so that a second copy can stand by,
- metrics and a test environment.

What it does not give you are the six ideas above. Those stay your responsibility.

**For policies:** start with `Warn` or `Audit`, read the results for a week, then switch to `Deny`. Write
messages that say what to do. Prefer a policy to a webhook whenever CEL can express the rule.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| The object is created and nothing happens | No controller runs, or it lacks permission | Read its log; `kubectl auth can-i --as=system:serviceaccount:...` |
| Everything is created, but the status stays empty | RBAC on `ferryroutes` does not include `ferryroutes/status` | Grant `get` and `patch` on the subresource too. This happened to us |
| A namespace stays `Terminating` | A finalizer whose controller is gone | Bring the controller back, or remove the finalizer and clean up by hand |
| The resource version of an idle object keeps rising | The controller writes something new on every pass | Write the status only when it differs |
| Fields vanish between two versions of a type | Renamed field with `strategy: None` | Only add fields, or run a conversion webhook |
| A policy has no effect | There is no binding, or its selector matches nothing | Check the binding and the labels of the namespace |
| A Deployment has no Pods and no failing Pod | A policy refuses them | `kubectl describe deployment`, read `ReplicaFailure` |
| Suddenly nobody can create Pods | A webhook with `failurePolicy: Fail` is down | Repair it, or delete its configuration for now |

## Break it, then fix it

A colleague wrote a policy: no init container may run without `runAsNonRoot`. Apply it to the namespace with
the label from above, then create a Pod that has no init container at all:

```bash
kubectl apply -f lessons/22-crds-operators-policy/manifests/broken.yaml
sleep 5
kubectl run ok --image=ferry/booking:v1
```

The Pod is refused. Explain why, and repair the expression without making the rule weaker.

<details>
<summary>Hint</summary>

Read the end of the error message. What does a Pod without init containers have in `spec.initContainers`: an
empty list, or nothing? Compare with how `image-policy.yaml` reads that field.

</details>

<details>
<summary>Solution</summary>

```text
expression 'object.spec.initContainers.all(...)' resulted in error: no such key: initContainers
```

The field does not exist, so the expression fails instead of returning true or false, and
`failurePolicy: Fail` turns a failed expression into a refusal. Ask for the field as an optional one, with an
empty list as the fallback:

```yaml
- expression: >-
    object.spec.?initContainers.orValue([])
      .all(c, c.?securityContext.?runAsNonRoot.orValue(false))
```

Setting `failurePolicy: Ignore` would also let the Pod through. It would do the same for every other mistake
in the expression, so the rule would no longer protect anything.

The API server type-checks policies and writes what it finds to `status.typeChecking`. Here it found nothing,
because the field is valid. It is only absent. Test a policy with an object that lacks every optional field.

</details>

## The story so far

A new ferry route is now five lines, checked as they arrive, and kept running by a controller. The cluster
refuses unpinned images. So far every workload has been small and could run on any node. Lesson 23
deals with the ones that cannot: AI workloads that need rare, expensive devices.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| CRD with validation | Your own type, with errors in your own words | An API you must keep compatible |
| Own controller | Knowledge applied continuously | A privileged service to run for years |
| Finalizer | Reliable clean-up outside Kubernetes | Deletion hangs when the controller is gone |
| Validating policy | No server, cannot be down on its own | Sees only one object at a time |
| Mutating policy | Sensible defaults everywhere | The file no longer matches what runs |
| Webhook | Any logic you like | A dependency inside every matching request |

## Check yourself

**1. You apply a CRD and an object of the new type. The object exists, and no Pod appears. What is missing?**

<details>
<summary>Answer</summary>

A controller. The CRD only teaches the API server to store and check the type. Something has to read the
objects and act on them.

</details>

**2. Why does the reconcile function receive only a name, and not the event that happened?**

<details>
<summary>Answer</summary>

Events can be missed, merged or repeated, for example during a restart. If the function reads the present
state and corrects it, none of that matters. The event is a hint about where to look.

</details>

**3. When do you need a finalizer, and when is an owner reference enough?**

<details>
<summary>Answer</summary>

An owner reference is enough for whole objects in the same namespace (or for cluster-wide owners). A
finalizer is needed for everything garbage collection cannot see: resources outside the cluster, objects in
another namespace, or one entry in a shared object.

</details>

**4. A namespace has been `Terminating` since yesterday. How do you find the cause, and what do you check
before you remove a finalizer by hand?**

<details>
<summary>Answer</summary>

The conditions in the status of the namespace name the remaining type and the finalizer. Find out which
controller it belongs to and whether it can be started again. If not, find out what it would have cleaned up
and do that yourself, because removing the finalizer skips it.

</details>

**5. Your webhook checks image signatures. Would you choose `Fail` or `Ignore`?**

<details>
<summary>Answer</summary>

For a security rule, `Fail`: with `Ignore`, taking the webhook down switches the rule off. You then have to
earn that choice, with several replicas, a short timeout, and exemptions for `kube-system` and for the
namespace of the webhook itself.

</details>

**6. A policy on Pods refuses unpinned images. Why add one on Deployments too, and why only as a warning?**

<details>
<summary>Answer</summary>

People create Deployments. Without the second policy they see `created` and later wonder why there are no
Pods. A warning is enough there, because the rule on Pods already protects, whatever created them.

</details>

## Key points

- A CRD adds a type to the API, with validation in CEL. It is data until a controller acts on it.
- Reconcile the present state. Make every pass safe to repeat, and silent when nothing differs.
- Owner references clean up inside Kubernetes. Finalizers clean up everything else, and need their controller.
- Changing a field name between versions loses data, unless you convert it.
- Admission policies are stable, run inside the API server, and need a binding.
- A webhook that is down either blocks requests or stops protecting. Choose on purpose.
- The best operator is often the one you did not have to write.

## Clean up

Order matters, as you have seen. Delete the routes while the controller still runs:

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-22
cd lessons/22-crds-operators-policy/manifests
kubectl delete --ignore-not-found -f controller.yaml -f crd.yaml -f image-policy.yaml -f team-label.yaml \
  -f broken.yaml -f two-versions.yaml -f webhook-down.yaml
cd -
```

To check everything in this lesson automatically: `bash lessons/22-crds-operators-policy/verify.sh`

## Read more

- [Custom resources](https://kubernetes.io/docs/concepts/extend-kubernetes/api-extension/custom-resources/)
- [CRD versioning and conversion](https://kubernetes.io/docs/tasks/extend-kubernetes/custom-resources/custom-resource-definition-versioning/)
- [Finalizers](https://kubernetes.io/docs/concepts/overview/working-with-objects/finalizers/)
- [Validating admission policy](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/)
- [Mutating admission policy](https://kubernetes.io/docs/reference/access-authn-authz/mutating-admission-policy/)
- [Admission webhook good practices](https://kubernetes.io/docs/concepts/cluster-administration/admission-webhooks-good-practices/)
