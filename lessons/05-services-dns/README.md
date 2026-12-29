# 05. Services and DNS: one name for changing Pods

[Previous: Deployments](../04-deployments/README.md) | [Course home](../../README.md) | [Next: Configuration and Secrets](../06-config-secrets/README.md)

**Time:** 75 minutes | **Runs on:** the course cluster | **You need:** lesson 04

**After this lesson you can** give a set of Pods a stable name, explain how a request finds a Pod, choose
between the Service types, predict how traffic is spread and when it is not, and find out in a minute why
a Service refuses connections.

## In plain words

You need a taxi. You do not keep the private numbers of all the drivers in town, because drivers go on
holiday, change cars or stop working. You know the name of the taxi company, look up its one number, and
call.

Behind that number is a list: which cars are on shift right now. You are sent one of them. Which one does
not matter to you. When a driver goes home, the list changes, and the company's number stays the same.

There is a detail worth noticing. The choice is made **once, when you order**. If you keep the taxi waiting
outside and use it for twenty errands, the same driver does all twenty, even while five others drink
coffee. Ten extra cars on shift would not help him. To get another driver, you have to let this one go and
order again.

In Kubernetes the company with its one number is a **Service**. The list of cars on shift is an
**EndpointSlice**. The directory that turns the name into a number is the **cluster DNS**. And keeping the
taxi waiting is what modern programs do all the time, which leads to the biggest surprise in this lesson.

## Words you will meet

| Word | Meaning |
|---|---|
| Service | A stable name and address for a changing set of Pods |
| Selector | The labels a Pod must have to belong to a Service |
| EndpointSlice | The current list of Pod addresses behind a Service |
| ClusterIP | The virtual address of a Service, valid only inside the cluster |
| DNS | The system that turns names into addresses |
| kube-proxy | The program on each node that writes the rules for Service addresses |
| Headless Service | A Service without an address of its own: its name leads straight to the Pods |
| Keep-alive | Using one connection for many requests |
| NodePort | A port opened on every node for one Service |

## The problem

The booking service from lesson 04 repairs itself and can be updated. Every time it does so, its Pods are
replaced, and each new Pod has a new address. Suppose the ferry company's website should call it. Which
address do you put in the website's settings?

`10.244.2.39` works today. After the next update it belongs to nobody, or worse, to a different app. A
list of all three addresses is wrong three times as fast. And if you did keep a list, something would
have to choose from it, and skip the Pods that are not ready.

Clients need one name that never changes, with something behind it that always knows who can answer.

## How it works

[manifests/booking.yaml](manifests/booking.yaml) holds a Deployment with three copies, and this:

```yaml
apiVersion: v1
kind: Service
metadata:
  name: booking          # also becomes the DNS name
spec:
  selector:
    app: booking         # which Pods belong to it
  ports:
    - port: 80           # the port clients use
      targetPort: http   # the port of the Pod, by name or by number
```

The Service says nothing about the Deployment. It only knows labels. Any Pod in the same namespace with
`app: booking` that is ready will receive traffic, whoever created it.

`targetPort: http` refers to the name of a port in the Pod description. A plain `8080` works too. With a
name, the app can move to another port without a change to the Service.

```bash
kubectl create namespace lesson-05
kubectl config set-context --current --namespace lesson-05
kubectl apply -f lessons/05-services-dns/manifests/booking.yaml
kubectl run client --image=quay.io/curl/curl:8.17.0 --command -- sleep 3600
kubectl rollout status deployment/booking
kubectl wait --for=condition=Ready pod/client --timeout=60s
kubectl get service,endpointslice
```

```text
NAME              TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)   AGE
service/booking   ClusterIP   10.96.146.89   <none>        80/TCP    59s

NAME                                           ADDRESSTYPE   PORTS   ENDPOINTS
endpointslice.discovery.k8s.io/booking-tbjbf   IPv4          8080    10.244.2.39,10.244.2.40,10.244.1.30
```

You wrote one object and got a second one. The **EndpointSlice** is the list of cars on shift. A controller
keeps it up to date: whenever a Pod with the right label appears, disappears or changes its readiness, the list changes.
Older material shows `kubectl get endpoints` for this. That API is deprecated since 1.33, so get used to
the new one.

`client` is a Pod with `curl` in it. The address `10.96.146.89` exists only inside the cluster, so we
need someone inside to do the calling.

### From a name to a Pod

![Step 1: the client asks cluster DNS for booking. Step 2: DNS answers with the Service address. Step 3: the client connects to it, and rules on its own node pick one ready Pod at random. Step 4: the connection goes to that Pod. The rules are kept up to date by kube-proxy from the EndpointSlice.](images/service-path.png)

The surprising part is step 3. Nothing is listening on `10.96.146.89`. No machine has this address. It
appears only in rules inside the kernel of every node, written there by **kube-proxy**. When a program
opens a connection to it, the kernel swaps the destination for the address of a Pod before the first
packet leaves the node.

On a node of our cluster those rules look like this, shortened:

```text
booking -> 10.244.1.19:8080   mode random probability 0.33333333349
booking -> 10.244.2.27:8080   mode random probability 0.50000000000
booking -> 10.244.2.28:8080
```

Read them from top to bottom: take the first Pod in one case out of three, otherwise the second in one
case out of two, otherwise the last. Each gets a third. So a Service does not look at how busy a Pod is.
It throws dice.

This is the `iptables` mode, still the default in 1.38. The newer `nftables` mode copes better with very
large clusters, and a future release will make it the default. A third mode, `ipvs`, is deprecated.

One small consequence: `ping booking` fails, even when everything is fine. The rules cover the ports you
listed and nothing else. Test a Service with a request, not with a ping.

## The name

Inside the cluster, DNS is answered by a program called CoreDNS, which knows every Service. The full name
follows a fixed pattern:

```text
booking . lesson-05 . svc.cluster.local
Service   namespace   the cluster's own domain
```

Yet `http://booking/` was enough. The reason is a file that Kubernetes places in every container:

```bash
kubectl exec client -- cat /etc/resolv.conf
```

```text
search lesson-05.svc.cluster.local svc.cluster.local cluster.local
nameserver 10.96.0.10
options ndots:5
```

The `search` line lists endings to try. For `booking`, the first try is
`booking.lesson-05.svc.cluster.local`, and that is a hit. The list starts with the Pod's **own**
namespace, so the short name only works among neighbours. From another namespace:

```text
$ curl http://booking/
curl: (6) Could not resolve host: booking

$ curl http://booking.lesson-05/
{"app":"booking","greeting":"Welcome aboard","pod":"booking-d44fd658-mjkcc","version":"v1"}
```

`name.namespace` works everywhere in the cluster. Use it whenever the caller may live elsewhere.

### Names outside the cluster take a detour

`ndots:5` means: if a name has fewer than five dots, try the endings first. `example.com` has one dot. We
switched on query logging in CoreDNS and called it once:

```text
AAAA example.com.lesson-05.svc.cluster.local. NXDOMAIN
A    example.com.lesson-05.svc.cluster.local. NXDOMAIN
AAAA example.com.svc.cluster.local. NXDOMAIN
A    example.com.svc.cluster.local. NXDOMAIN
AAAA example.com.cluster.local. NXDOMAIN
A    example.com.cluster.local. NXDOMAIN
AAAA example.com. NOERROR
A    example.com. NOERROR
```

`NXDOMAIN` means "no such name". `A` asks for an IPv4 address and `AAAA` for IPv6. That makes eight
questions for one name, six of them pointless. With a dot at the end, `http://example.com./`, the name
counts as complete, and only two were sent. For most apps this does not matter. For one that calls
outside services thousands of times a second, the final dot, or a lower `ndots` in the Pod's `dnsConfig`,
takes real load off the cluster DNS. Test it first: some servers do not accept a host name with a final
dot.

## Spreading the load, and when it does not spread

Three Pods and 3,000 requests, a new connection for each:

```bash
kubectl exec client -- sh -c 'curl -s -H "Connection: close" "http://booking/?n=[1-3000]" |
  grep -o "booking-[a-z0-9-]*" | sort | uniq -c'
```

```text
    963 booking-d44fd658-cncxw
   1006 booking-d44fd658-dqp4x
   1031 booking-d44fd658-kgtkl
```

That is close to a third each, as the dice promise. Now remove `-H "Connection: close"`. Then `curl` does
what nearly every HTTP library does by default, and keeps its connection open for the next request:

```text
   3000 booking-d44fd658-dqp4x
```

**One Pod did all the work. Two did nothing.**

![With a new connection per request, three Pods answered 963, 1,006 and 1,031 of 3,000 requests. With one connection kept open, one Pod answered all 3,000.](images/keep-alive.png)

The rules in the kernel act when a connection is **opened**. Everything that follows on it goes to the
same Pod. The Service never sees requests, only connections. It cannot spread what it cannot see.

It gets more interesting when you try to help. While one such client was busy, we raised the count from
three Pods to six:

```text
   2000 booking-d44fd658-dqp4x
```

All 2,000 requests still went to the first Pod. The new ones were ready and idle. If your busiest Pod is
overloaded and you add more, existing clients do not move.

More clients soften the effect, but do not remove it. Ten clients with one connection each, tried four
times, landed on the three Pods like this:

| Try | Pod 1 | Pod 2 | Pod 3 |
|---|---|---|---|
| 1 | 3 | 4 | 3 |
| 2 | 6 | 2 | 2 |
| 3 | 4 | 5 | 1 |
| 4 | 2 | 5 | 3 |

In the third try one Pod had five times the work of another.

Keeping connections open is still right, because opening one takes time. So choose a remedy that fits:

- **Close connections now and then.** Many servers and client libraries have a maximum age or a maximum
  number of requests per connection. This is the simplest fix.
- **Put something in between that understands HTTP**, such as a Gateway (lesson 11). It spreads requests,
  not connections.
- **Let the client choose**, with a headless Service, as described below.

This matters most for gRPC and HTTP/2, which are built to send everything over a single connection.

And when the chosen Pod goes away? We deleted it in the middle of 1,500 requests. The app finished its
open work and closed the connection. `curl` opened a new one, and the rules picked another Pod: 635
answers came from the first, 865 from the second, and none were lost.

## Four ways to publish a Service

[manifests/more-services.yaml](manifests/more-services.yaml) adds three more Services for the same Pods:

```bash
kubectl apply -f lessons/05-services-dns/manifests/more-services.yaml
kubectl get services
```

```text
NAME               TYPE           CLUSTER-IP     EXTERNAL-IP   PORT(S)        AGE
booking            ClusterIP      10.96.146.89   <none>        80/TCP         44s
booking-headless   ClusterIP      None           <none>        8080/TCP       4s
booking-lb         LoadBalancer   10.96.62.149   <pending>     80:31126/TCP   4s
booking-nodeport   NodePort       10.96.46.252   <none>        80:32678/TCP   4s
```

The types build on each other. A NodePort Service also has a cluster address, and a LoadBalancer Service
normally also has a node port.

**ClusterIP** is the default: reachable inside the cluster only. Most Services should stay that way.

**NodePort** opens the same port, from 30000 to 32767, on every node. In the course cluster the nodes are
containers, and you can reach them from the terminal where you run `kubectl`. Give the nodes a
moment to write their rules, then ask all three:

```bash
sleep 3
port=$(kubectl get service booking-nodeport -o jsonpath='{.spec.ports[0].nodePort}')
for address in $(kubectl get nodes -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}'); do
  curl "http://$address:$port/"
done
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"booking-d44fd658-9xhwq","version":"v1"}
{"app":"booking","greeting":"Welcome aboard","pod":"booking-d44fd658-5wxxg","version":"v1"}
{"app":"booking","greeting":"Welcome aboard","pod":"booking-d44fd658-9xhwq","version":"v1"}
```

The first address is the control-plane node. It answers although it runs no booking Pod. Every node has the same rules and passes
the connection on. A NodePort is handy for a test. For real users it is awkward: an odd port number, and
the address of a machine that may be replaced.

**LoadBalancer** asks the environment for a real load balancer with a public address. On a cloud platform
one appears after a moment. The course cluster has nobody to ask, so `<pending>` stays forever. That is
not an error, only an unanswered question. In lesson 24 a cloud answers it.

**ExternalName** is the odd one out. It only creates a DNS alias for a name outside the cluster, with no
address and no rules.

### Headless: give me all the numbers

With `clusterIP: None`, DNS answers with the Pods themselves:

```bash
kubectl exec client -- nslookup booking-headless.lesson-05.svc.cluster.local
```

```text
Name:	booking-headless.lesson-05.svc.cluster.local
Address: 10.244.2.39
Name:	booking-headless.lesson-05.svc.cluster.local
Address: 10.244.2.40
Name:	booking-headless.lesson-05.svc.cluster.local
Address: 10.244.1.30
```

Now the client is responsible for choosing, and for noticing changes. A gRPC client that spreads its own
load wants exactly this. So does a database, where each copy is different and you must reach a particular
one (lesson 09). Note that the port is 8080 here. Without rules in between, nothing translates 80 to
8080.

### port-forward is for you, not for users

`kubectl port-forward service/booking 8080:80` opens a tunnel from your computer. The word `service` in
that command promises more than it does. It picks **one** Pod at the start and stays with it. All 60 of
our test requests went to the same Pod. When we deleted that Pod, the tunnel ended:

```text
error: lost connection to pod
```

It is excellent for a quick look. It does not test your Service: the tunnel goes through the API server
straight to a Pod and never touches the rules.

## When a Service does not answer

We broke a Service in several ways and wrote down what the client saw:

| Fault | What `curl` reports | How fast |
|---|---|---|
| The selector matches no Pod | `(7) Could not connect to server` | At once, a few milliseconds |
| The wrong `targetPort` | `(7) Could not connect to server` | At once, a few milliseconds |
| No Pod is ready | `(7) Could not connect to server` | At once, a few milliseconds |
| A port that the Service does not have | `(28) Operation timed out` | Never answers |
| A misspelt Service name | `(6) Could not resolve host` | 5 seconds here |

Look at the first two. You might expect a Service that finds no Pods to behave differently from one that
finds them and knocks on the wrong door. **From the client's side they are identical.** In the first case
the node itself refuses, since it has nowhere to send the connection. In the second the connection
arrives, and the Pod refuses because nothing listens there. The client only hears "refused".

The difference is visible in one place only. Make both mistakes yourself and look:

```bash
kubectl create service clusterip wrong-selector --tcp=80:8080
kubectl set selector service/wrong-selector app=bokking
kubectl create service clusterip wrong-target --tcp=80:9090
kubectl set selector service/wrong-target app=booking
sleep 3
kubectl exec client -- curl -sS http://wrong-selector/
kubectl exec client -- curl -sS http://wrong-target/
kubectl get endpointslices
```

Both calls are refused with the same message. The list has a line for every Service; these are the two new
ones:

```text
NAME                   ADDRESSTYPE   PORTS     ENDPOINTS
wrong-selector-bzftr   IPv4          <unset>   <unset>
wrong-target-7w9zw     IPv4          9090      10.244.2.40,10.244.1.30,10.244.2.39
```

So this is the order to check in:

1. **Does the name resolve?** If not, check the spelling and the namespace.
2. **Does it time out?** Compare the port in your request with `port` in the Service. A network policy can
   also cause this (lesson 16).
3. **Is it refused?** Look at the EndpointSlice. Empty means the selector and the labels do not match.
4. **Are there addresses?** Then compare its `PORTS` column with the port that the app listens on.
5. **Are the port and the addresses right?** Then ask whether the Pods are ready.

The fifth step hides a trap. When all three Pods stopped being ready, this command still listed three
addresses. The list contains Pods that are not ready too, marked `ready: false`, and the short output does
not show the mark. `kubectl describe service booking` or `kubectl get pods` does.

As for the misspelt name: the five seconds are not Kubernetes being slow. The three endings were rejected
in less than a millisecond each. Then the bare name was passed on to the DNS server outside the cluster,
and ours did not reply. Yours may answer at once.

## Design guidance

- **Give every app a Service**, even with one copy. Addresses of Pods do not belong in settings.
- **Call it by `name.namespace`** when the caller may be in another namespace.
- **Set a readiness probe.** Without one, a Pod gets traffic as soon as its process starts (lesson 07).
- **Name your ports** and use the name in `targetPort`.
- **Assume that connections stick.** Set a maximum connection age before you need it.
- **Keep Services internal.** For web traffic, one Gateway in front of many ClusterIP Services is cheaper
  and safer than one load balancer each (lesson 11).
- **Do not rely on a Service to protect anything.** Every Pod in the cluster can reach every ClusterIP
  unless a network policy says no (lesson 16).

If you want a client always to reach the same Pod, there is `sessionAffinity: ClientIP`. Treat it as a
last resort. It works by the caller's address, so many users behind one address all land on one Pod. It is
better to keep session data outside the Pod.

To keep traffic close, and to avoid paying for traffic between zones, a Service can state a preference
with `trafficDistribution`. It is a preference for nearby Pods, so check that no Pod gets too much as a
result.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Refused, and the EndpointSlice shows `<unset>` | Selector and Pod labels differ | Compare `kubectl describe service` with `kubectl get pods --show-labels` |
| Refused, and the EndpointSlice has addresses | Wrong `targetPort`, or Pods that are not ready | Compare it with the port in the app's log, then check `READY` |
| Time-out on a Service that exists | You used the Pod's port instead of the Service's | Use `port`, not `targetPort` |
| `Could not resolve host`, but the Service exists | The caller is in another namespace | Use `name.namespace` |
| One Pod is busy and the others idle | Long-lived connections | Limit their age, or balance by request |
| `EXTERNAL-IP` stays `<pending>` | No load balancer provider in this cluster | Use a Gateway, a NodePort or `port-forward` |
| `ping` fails | The rules cover only the listed ports | Test with a real request |

## Break it, then fix it

A colleague added a ticket service. Its Pods are healthy, but nobody can reach it:

```bash
kubectl apply -f lessons/05-services-dns/manifests/broken.yaml
kubectl rollout status deployment/tickets
kubectl get pods -l app=tickets
kubectl exec client -- curl -sS http://tickets/
```

There are **two** mistakes in [manifests/broken.yaml](manifests/broken.yaml). Find and fix them, one at a
time. After the first fix, run `curl` again before you go on, and explain what you see.

<details>
<summary>Hint</summary>

The message is the same before and after the first fix, so it cannot guide you. The EndpointSlice can:
`kubectl get endpointslices -l kubernetes.io/service-name=tickets`. Look first at `ENDPOINTS`, then at
`PORTS`. The app writes the port it listens on in its first log line.

</details>

<details>
<summary>Solution</summary>

The selector says `app: ticket`, and the Pods are labelled `app: tickets`. The EndpointSlice is empty.
Correct it, apply, and two addresses appear. `curl` still reports `Could not connect to server`.

Nothing changed for the client, but you have made progress: now there are endpoints, and they show port
80. The app listens on 8080, as `kubectl logs deployment/tickets` confirms. Change `targetPort: 80` to
`targetPort: 8080`, apply again, and the service answers.

If you trusted only the error message, you would have concluded that the first fix was wrong and undone
it. That is how two small mistakes turn into a long evening.

</details>

## The story so far

Other programs in the cluster can now call the booking service by name. They do not notice when its Pods
are replaced, and you know where to look when something is refused. Still missing: people outside
the cluster have no proper way in, which is the subject of lesson 11. And every copy greets passengers
with the same words, fixed in its image. Lesson 06 moves settings and passwords out of the image.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| ClusterIP | Simple, internal, no extra parts | Not reachable from outside |
| NodePort | Works on any cluster | Odd ports, tied to machine addresses |
| LoadBalancer | A real public address | A cloud resource, and a bill, for each Service |
| Headless | The client sees and chooses every Pod | The client must spread load and follow changes |
| Long-lived connections | Fast requests | Uneven load, and new Pods stay idle |
| Balancing by request, through a Gateway | Even load for HTTP and gRPC | One more part to run |

## Check yourself

**1. How does a Service know which Pods to use, and what happens when one is replaced?**

<details>
<summary>Answer</summary>

By labels. A controller lists the Pods that match the selector, with their readiness, in an
EndpointSlice. When a Pod is replaced, the list changes, kube-proxy updates the rules on every node, and
new connections go to the new Pod. The name and the address of the Service stay the same.

</details>

**2. You scale from three Pods to ten because one is overloaded. It stays overloaded. Why?**

<details>
<summary>Answer</summary>

Clients keep their connections open, and a connection stays with the Pod it was given. New Pods only
receive new connections. Close connections from time to time, or put a proxy in between that spreads
requests.

</details>

**3. `curl http://orders/` is refused at once. What is the first thing you look at?**

<details>
<summary>Answer</summary>

The EndpointSlice. If it is empty, the selector does not match the labels of any Pod. If it has
addresses, check the target port, and then whether the Pods are ready. The client cannot tell these cases
apart.

</details>

**4. The same request works in namespace `shop` and fails in namespace `reports` with "could not resolve host". Why?**

<details>
<summary>Answer</summary>

A short name is completed with the caller's own namespace first. In `reports` that gives a name that does
not exist. Use `orders.shop`.

</details>

**5. `kubectl port-forward service/booking` works. Does that prove the Service works?**

<details>
<summary>Answer</summary>

No. It uses the Service only to find one Pod, and then goes to that Pod directly through the API server.
Neither the cluster address nor the DNS name nor the rules on the nodes are tested. Send a request from a
Pod inside the cluster instead.

</details>

**6. When would you choose a headless Service?**

<details>
<summary>Answer</summary>

When the client needs to know the individual Pods: because it spreads the load itself, as many gRPC
clients can, or because the Pods are not equal, as in a database with one primary copy.

</details>

## Key points

- A Service is a stable name and address. An EndpointSlice is the current list behind it.
- The address is not a machine or a program, only rules on every node.
- Each connection goes to a random ready Pod. Requests on an open connection all go to the same one.
- Adding Pods does not relieve clients that are already connected.
- Short names work within a namespace, `name.namespace` everywhere.
- "Refused" can mean no Pods, the wrong port or no ready Pods. Only the EndpointSlice and the Pods tell
  you which.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-05
```

To check everything in this lesson automatically: `bash lessons/05-services-dns/verify.sh`

## Read more

- [Service](https://kubernetes.io/docs/concepts/services-networking/service/)
- [DNS for Services and Pods](https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/)
- [Virtual IPs and service proxies](https://kubernetes.io/docs/reference/networking/virtual-ips/)
- [Debug Services](https://kubernetes.io/docs/tasks/debug/debug-application/debug-service/)
