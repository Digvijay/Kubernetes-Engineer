# 16. Network policy: close the inside doors

[Previous: Pod security and supply chain](../15-pod-security-supply-chain/README.md) | [Course home](../../README.md) | [Next: Observability](../17-observability/README.md)

**Time:** 60 to 75 minutes | **Runs on:** the course cluster | **You need:** lessons 05 and 14

**After this lesson you can** decide which Pods may talk to each other, close a namespace without breaking
name lookups, read a policy that means something other than its author thought, prove that a rule works, and
say what network policies cannot do.

## In plain words

A hospital guards its main entrance well. Behind it, every corridor door swings freely: from the gift shop you
can walk to the operating theatres, the kitchen and the room where the medicines are kept. On quiet days nobody
minds.

Then one ward has an infection. Now each open door is a way for it to travel.

So every ward gets two short lists: who may come **in**, and where people from this ward may **go**. A nurse
who walks from surgery to the pharmacy must be on both, the exit list of surgery and the entrance list of the
pharmacy. As soon as a ward has a list, anybody who is not on it stays out. The infection stays where it is.

On the first morning a new nurse gets lost. She is allowed to go to the pharmacy, but she does not know where it
is, and nobody put the information desk on her list. So she cannot even ask.

A Kubernetes cluster starts with all inside doors open. **NetworkPolicy** writes the lists. And almost
everybody forgets the information desk.

## Words you will meet

| Word | Meaning |
|---|---|
| NetworkPolicy | An object that lists which connections some Pods may have |
| Ingress | Traffic coming into a Pod (not the Ingress object of lesson 11) |
| Egress | Traffic going out of a Pod |
| Isolated | A Pod for which at least one policy exists in that direction: only listed traffic passes |
| Default deny | A policy that selects every Pod and allows nothing |
| Network plugin | The software that connects Pods, and that must carry out the policies |
| kindnet | The network plugin that kind installs by default |
| Service mesh | Extra software that adds encryption, identity and rules about requests to traffic between Pods |

## The problem

[manifests/app.yaml](manifests/app.yaml) starts a small ferry company: `booking`, `payments`, a `website`
that needs `booking`, and a `stranger` that needs nothing. A second namespace belongs to the operations team.
[reach.sh](reach.sh) prints who can reach what, by really trying:

```bash
kubectl create namespace lesson-16
kubectl config set-context --current --namespace lesson-16
kubectl apply -f lessons/16-network-policy/manifests/app.yaml
kubectl apply -f lessons/16-network-policy/manifests/operations.yaml
kubectl wait --for=condition=Ready pod --all --timeout=90s
kubectl wait --for=condition=Ready pod --all --namespace lesson-16-operations --timeout=90s
bash lessons/16-network-policy/reach.sh lesson-16 lesson-16-operations
```

```text
FROM                                 booking  payments
website                              yes      yes
stranger                             yes      yes
lesson-16-operations/monitoring      yes      yes
lesson-16-operations/intern-laptop   yes      yes
```

Everybody reaches everything, including the payments service, including from another namespace. **A namespace is
not a wall for traffic.** If one Pod is taken over, the next step for the intruder is a simple web request.

## How it works

A policy selects Pods and lists what is allowed. Two rules explain nearly all of its behaviour:

1. **A Pod without a policy is open.** As soon as one policy selects it for a direction, that direction is closed
   except for what is listed.
2. **Policies only add.** If several select the same Pod, everything that any of them allows is allowed. There is no
   "deny" rule and no order.

So the usual way is to close everything, then open what is needed.

### Close every door

[manifests/deny-all.yaml](manifests/deny-all.yaml) is the shortest useful policy:

```yaml
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata:
  name: deny-all
spec:
  podSelector: {}                  # every Pod in this namespace
  policyTypes: [Ingress, Egress]   # no rules follow, so nothing is allowed
```

```bash
kubectl apply -f lessons/16-network-policy/manifests/deny-all.yaml
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16 lesson-16-operations
```

```text
FROM                                 booking  payments
website                              -        -
stranger                             -        -
lesson-16-operations/monitoring      -        -
lesson-16-operations/intern-laptop   -        -
```

The table shows that this cluster enforces policies. Do not take that for granted. **The API server accepts a
NetworkPolicy even when nothing enforces it.** Enforcement is the job of the network plugin. If yours does not support
policies, the object is stored, `kubectl get networkpolicy` lists it, and all traffic still flows. There is no warning.

You may read that kind does not enforce policies. That was true of older versions. With kind 0.33, its built-in
kindnet does, as the table shows. Do not rely on memory for your own clusters, or on this page. Run the test.

### Open exactly one path

The website needs the booking service. That takes **two** policies, because both ends are closed. From
[manifests/allow-booking.yaml](manifests/allow-booking.yaml):

```yaml
metadata:
  name: website-to-booking          # the caller may go out
spec:
  podSelector:
    matchLabels: {app: website}
  policyTypes: [Egress]
  egress:
    - to:
        - podSelector:
            matchLabels: {app: booking}
      ports:
        - {protocol: TCP, port: 8080}   # the port of the Pod, not of the Service
---
metadata:
  name: booking-from-website        # the receiver lets it in
spec:
  podSelector:
    matchLabels: {app: booking}
  policyTypes: [Ingress]
  ingress:
    - from:
        - podSelector:
            matchLabels: {app: website}
      ports:
        - {protocol: TCP, port: 8080}
```

Replies need no rule. An allowed connection may be answered.

```bash
kubectl apply -f lessons/16-network-policy/manifests/allow-booking.yaml
sleep 2
time kubectl exec website -- wget -qO- -T 5 http://booking/ || true
```

```text
wget: bad address 'booking'
command terminated with exit code 1

real	0m20.509s
```

## The information desk

Both doors are open, and it still fails. The message says neither "forbidden" nor "timed out", but "bad address", after
20 seconds. Use the Service's address instead of its name:

```bash
address=$(kubectl get service booking -o jsonpath='{.spec.clusterIP}')
kubectl exec website -- wget -qO- -T 5 "http://$address/"
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"booking-55b7d76f4f-ph985","version":"v1"}
```

That works. So the path is fine and the **name** is the problem. To turn `booking` into an address, the Pod asks the
cluster's DNS service, which runs in the namespace `kube-system`. That is a connection going out, and `deny-all` closed
it.

![What one request needs once everything is denied. The website first asks the cluster DNS for the address, allowed by allow-dns. Then its own exit door must allow booking, then the entrance door of booking must allow website, and booking answers. If either door is closed, the request times out.](images/two-doors.png)

This is the most common trouble with network policies, and it is hard to recognise, because the error talks about names
and the cause is a closed door. The remedy is a policy for everybody,
[manifests/allow-dns.yaml](manifests/allow-dns.yaml):

```yaml
spec:
  podSelector: {}
  policyTypes: [Egress]
  egress:
    - to:
        - namespaceSelector:
            matchLabels:
              kubernetes.io/metadata.name: kube-system   # set by Kubernetes on every namespace
          podSelector:
            matchLabels:
              k8s-app: kube-dns
      ports:
        - {protocol: UDP, port: 53}
        - {protocol: TCP, port: 53}
```

```bash
kubectl apply -f lessons/16-network-policy/manifests/allow-dns.yaml
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16 lesson-16-operations
```

```text
FROM                                 booking  payments
website                              yes      -
stranger                             -        -
lesson-16-operations/monitoring      -        -
lesson-16-operations/intern-laptop   -        -
```

One `yes`, exactly where we want it. Apply `deny-all` and `allow-dns` together, always. Include TCP as well as UDP:
long DNS answers use it.

### Services have ports, Pods have ports

The Service `booking` listens on port 80 and forwards to 8080. We wrote 80 in the policies, as one would naturally do:

```text
wget: download timed out
```

By the time a policy is checked, the Service address has already been replaced by a Pod's address and port. Policies see
**Pods**. That is why they select by label, cannot name a Service, and need the container's port.

## One dash too many

The operations team asks for access: "our monitoring Pods, in our namespace". Here is a policy that a careful person might
write, [manifests/selectors-or.yaml](manifests/selectors-or.yaml):

```yaml
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              team: operations
        - podSelector:
            matchLabels:
              app: monitoring
```

And here is [manifests/selectors-and.yaml](manifests/selectors-and.yaml). Look for the difference:

```yaml
  ingress:
    - from:
        - namespaceSelector:
            matchLabels:
              team: operations
          podSelector:
            matchLabels:
              app: monitoring
```

One dash. In the first, `from` is a list with **two** entries, and matching either is enough. In the second, there is
**one** entry with two conditions, and both must match.

![Two versions of a rule and whom they admit. With two entries, meaning OR, monitoring in operations, the intern laptop in operations and monitoring in the policy's own namespace all get in. With one entry, meaning AND, only monitoring in operations does.](images/and-or.png)

```bash
kubectl apply -f lessons/16-network-policy/manifests/selectors-or.yaml
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16 lesson-16-operations
kubectl apply -f lessons/16-network-policy/manifests/selectors-and.yaml
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16 lesson-16-operations
```

| Caller | Two entries (OR) | One entry (AND) |
|---|---|---|
| `lesson-16-operations/monitoring` | yes | yes |
| `lesson-16-operations/intern-laptop` | **yes** | no |

The first version let in the whole operations namespace, including the intern's laptop. Both files are valid, both make
the requested thing work, and a test of "can monitoring get in?" passes for both. **Test who must stay out, too.**

`kubectl describe` shows how Kubernetes understood it. The first policy prints two separate `From:` blocks:

```text
    From:
      NamespaceSelector: team=operations
    From:
      PodSelector: app=monitoring
```

and the second prints one block with both lines.

## What a policy does not stop

We tried to get around `deny-all`. Four results worth knowing:

**Connections that are already open.** We opened a connection to `booking`, applied `deny-all`, and checked that new
requests failed. Then we sent another request through the old connection. It was answered. The documentation leaves this
to each network plugin, so do not count on either behaviour. When a policy must cut off an intruder, restart the Pods as
well.

**The Pod's own machine.** From the machine that runs `booking`, we still got an answer. From the other worker we did
not. This is by design: the kubelet must reach its Pods for health checks, which is why `booking` stayed ready the whole
time. It also means that a Pod using the host's network is treated like the machine.

**Administrators.** `kubectl port-forward` and `kubectl exec` kept working. They go through the API server and the kubelet,
so RBAC (lesson 14) controls them, not network policy.

**DNS as a way out.** With only `allow-dns` in place, a Pod could not open `http://kubernetes.io`, but it could still look
the name up. Programs can hide data in such lookups. Closing that gap needs a tool that understands DNS.

And rules take a moment. In our test, blocking began about one second after `kubectl apply`. There is no field that tells
you when a policy is active everywhere.

## Beyond NetworkPolicy

NetworkPolicy knows addresses, ports and labels. In version 1.38 it still cannot:

- deny something explicitly, or set a rule for the whole cluster
- tell `GET /bookings` from `DELETE /bookings`
- allow an outside service by name, such as `api.example.com`
- encrypt traffic, or prove who the caller is
- report what it blocked

| You need | Look at |
|---|---|
| Rules by HTTP method or DNS name, and a view of blocked traffic | A network plugin with its own policy types, such as Cilium |
| Encryption and a proven identity between services | A service mesh, such as Istio or Linkerd |
| Rules for the whole cluster that namespaces cannot undo | ClusterNetworkPolicy |

**ClusterNetworkPolicy** comes from the Kubernetes network policy subproject and is an add-on, not part of a cluster. Older
articles describe two objects, AdminNetworkPolicy and BaselineAdminNetworkPolicy. They were merged into this one. It
became **beta** (`v1beta1`) in release 0.3.0 in November 2026. It adds what NetworkPolicy lacks: `Accept`, `Deny` and
`Pass`, priorities, and two tiers. The `Admin` tier is checked before the namespaces' own policies, the `Baseline` tier
after them. The project lists Calico and Cilium 1.20 or newer among the implementations. The course cluster has neither
the object type nor a plugin for it.

Start with NetworkPolicy. It is stable, it works with every plugin that supports policies, and it stops the most common
attack: the simple request from one Pod to the next.

## Design guidance

- **Give every new namespace `deny-all` and `allow-dns` on the first day.** Adding them to a running system means
  discovering every connection the hard way.
- **Write one policy for each connection**, named after it: `website-to-booking`. People will read these during an incident.
- **Start with ingress if you must choose.** It protects your service whatever the caller does. Egress limits what a
  captured Pod can do, and causes more surprises.
- **Protect the labels.** Whoever can label a namespace `team: operations` is in the operations team, as far as your policy
  knows. The label `kubernetes.io/metadata.name` cannot be changed, so prefer it for sensitive rules.
- **Keep addresses for the outside.** `ipBlock` suits external networks. Pod addresses change all the time.
- **Test both directions**: what must work, and what must not.

**Introducing it in a running system.** List the connections first, from your service list, a mesh or a plugin that shows
flows. Add the allow rules. Add `deny-all` last, one namespace at a time, with somebody watching.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `bad address` after a long wait | DNS is blocked | Add `allow-dns` |
| Works by address, not by name | The same | The same |
| `download timed out`, rule looks right | The Service port instead of the Pod port | Use the container's port |
| Still blocked after opening one side | The other side is closed | Allow egress **and** ingress |
| Too many Pods get in | Two list entries where you meant one | Remove the dash; read `kubectl describe` |
| Policies have no effect at all | The network plugin does not enforce them | Test with `deny-all`; change the plugin |
| A rule in the file does nothing | `policyTypes` does not name its direction | See the exercise |

## Break it, then fix it

The website now needs `payments` as well. A colleague adds two policies:

```bash
kubectl apply -f lessons/16-network-policy/manifests/broken.yaml
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16
```

`website` still cannot reach `payments`. The labels and ports are right, and there are no errors. Find the cause with
`kubectl describe networkpolicy`.

<details>
<summary>Hint</summary>

The file contains two policies. For each one, compare what `describe` says about egress and ingress with what the author
wanted.

</details>

<details>
<summary>Solution</summary>

`kubectl describe networkpolicy website-to-payments` says `Not affecting egress traffic`. The file has an `egress` section,
but `policyTypes: [Ingress]`. Only the listed types count, and the rest is accepted and ignored. What remains is a policy
that allows nobody to call `website`. Here that changes nothing, because `deny-all` had already closed that direction. In a
namespace without `deny-all`, it would have cut `website` off from its callers.

```bash
sed 's/policyTypes: \[Ingress\]/policyTypes: [Egress]/;/^---/q' \
  lessons/16-network-policy/manifests/broken.yaml | kubectl apply -f -
sleep 2
bash lessons/16-network-policy/reach.sh lesson-16
```

```text
FROM                                 booking  payments
website                              yes      yes
stranger                             -        -
```

</details>

## The story so far

The ferry company's services can now talk only to those they need. An intruder who takes over one Pod finds closed doors.
We found every problem in this lesson by trying things by hand. A real system needs to tell you by itself when something is
wrong, and lesson 17 gives it a voice.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Default deny | A captured Pod can do little | Every new connection needs a rule |
| Ingress rules only | Simple, protects each service | A captured Pod can still call the internet |
| Ingress and egress | Both ends agree | Twice the rules, and DNS to remember |
| Plain NetworkPolicy | Works with every plugin that supports policies | No names, no HTTP, no log of what was blocked |
| Mesh or a plugin's own rules | Identity, encryption, finer rules | More software to run, less portable |

## Check yourself

**1. You apply `deny-all` and everything still works. What do you conclude?**

<details>
<summary>Answer</summary>

Most likely the network plugin does not enforce policies: the API server stores them either way. Check also that the policy is
in the right namespace, and that you tested with new connections.

</details>

**2. A Pod reports `bad address`. Why might that be a network policy?**

<details>
<summary>Answer</summary>

Looking up a name is itself an outgoing connection to the cluster's DNS. A policy that isolates the Pod for egress blocks it
unless a rule allows it.

</details>

**3. Two policies select the same Pod. One allows port 8080, the other allows port 9090. What is allowed?**

<details>
<summary>Answer</summary>

Both. Policies add up, and no order or priority exists. You cannot use one policy to take away what another allows.

</details>

**4. What is the difference between one `from` entry with two selectors and two entries with one selector each?**

<details>
<summary>Answer</summary>

One entry means both must match. Two entries mean either is enough, which is usually far wider than intended.

</details>

**5. You find an intruder in a Pod and apply a policy that denies everything. Is the intruder cut off?**

<details>
<summary>Answer</summary>

Not for certain. In our cluster a connection that was already open kept working. Isolate the Pod with the policy, then end its
connections by removing or restarting it, after you have saved what you need for the investigation.

</details>

## Key points

- Inside a cluster, everything can reach everything until you say otherwise, across namespaces too.
- The API server accepts policies that nobody enforces. Test yours.
- A connection needs egress on one side and ingress on the other, and usually DNS first.
- Policies see Pods: labels and container ports, not Services.
- One dash turns AND into OR. Test who must stay out.
- Open connections, the Pod's own machine and administrators are not stopped.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-16 lesson-16-operations
```

To check everything in this lesson automatically: `bash lessons/16-network-policy/verify.sh`

## Read more

- [Network policies](https://kubernetes.io/docs/concepts/services-networking/network-policies/)
- [Declare a network policy](https://kubernetes.io/docs/tasks/administer-cluster/declare-network-policy/)
- [Network Policy API: ClusterNetworkPolicy](https://network-policy-api.sigs.k8s.io/)
