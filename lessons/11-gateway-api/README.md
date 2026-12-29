# 11. Gateway API: let the outside world in

[Previous: Jobs and DaemonSets](../10-jobs-daemonsets/README.md) | [Course home](../../README.md) | [Next: Scheduling](../12-scheduling/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster, plus an add-on this lesson installs | **You need:** lessons 04 and 05

**After this lesson you can** bring web traffic into a cluster, route it by host name, path and header,
send a measured share of requests to a new version, serve HTTPS, share one entrance safely between
teams, and plan a move away from Ingress.

## In plain words

Picture a castle that has opened to the public. The mason who built the gatehouse decided what kind of
gate it is: drawbridge, portcullis, thickness of the doors. The keeper of the castle decides which
gates are open today, at what hours, and which craftsmen in the courtyard may put up a signpost there.
Each craftsman then writes a signpost of their own: *bread this way, armour that way*.

Nobody does all three jobs. The baker does not need to understand drawbridges, and the keeper does not
want to approve every new kind of bread. And a baker who wants to try a new recipe can write "nine
visitors to the old oven, the tenth to the new one" without asking anybody.

Older clusters had a single signpost at the gate, and everybody scribbled on it. **Gateway API**
splits it into three documents, one for each role. That sounds like more paperwork. In practice it is what
lets several teams share one entrance without stepping on each other.

## Words you will meet

| Word | Meaning |
|---|---|
| Ingress | The older Kubernetes object for web traffic from outside; still supported, no longer developed |
| Gateway API | Its successor: a family of objects for routing traffic |
| GatewayClass | Names the software that will run gateways, and its settings |
| Gateway | One entrance: ports, host names, certificates, and who may use it |
| Listener | One door of a Gateway: a port and protocol, often with a host name |
| HTTPRoute | Rules that send matching requests to Services |
| ReferenceGrant | Permission from one namespace for another to point at its objects |
| Controller | A program that watches such objects and makes reality match; here it runs the proxies |
| TLS termination | Ending the encryption at the entrance, so the traffic behind it is plain HTTP |
| Canary | A small share of real traffic sent to a new version first |

## The problem

Lesson 05 gave the booking service a stable name, but only inside the cluster. A Service of type
`NodePort` or `LoadBalancer` opens it to the outside, one entrance per Service. It knows addresses and
ports, nothing else. It cannot say "this host name goes here, that path goes there", hold a
certificate, or send one request in ten to a new version.

**Ingress** was the first answer, and it is deliberately small: host, path, certificate. Everything
beyond that went into annotations, free-text notes that each product reads in its own way. Here is a
ten percent canary with the most popular Ingress controller, from
[manifests/old-ingress.yaml](manifests/old-ingress.yaml):

```yaml
kind: Ingress
metadata:
  name: booking-canary
  annotations:
    nginx.ingress.kubernetes.io/canary: "true"
    nginx.ingress.kubernetes.io/canary-weight: "10"
```

Kubernetes does not check those two lines. A typing mistake is accepted in silence, and another
controller ignores them. There is also only one object, so whoever may edit the route may also edit
the certificate and the entrance itself.

### Where Ingress stands today

Two separate things are easily confused, so here they are as of December 2026:

- **The Ingress API is frozen, not removed.** It is stable, it still works in 1.38, and the project says it
  has no plans to remove it. It also gets no further changes, and the documentation recommends Gateway API
  instead.
- **The Ingress NGINX controller is retired.** This was the widely used program from
  `kubernetes/ingress-nginx`. Its retirement was
  [announced in November 2025](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/) with
  maintenance until March 2026. The last release, v1.15.1, is from 19 March 2026 and the repository is now
  a read-only archive. Existing installations keep running, but nobody fixes security problems in them.

If you use another Ingress controller, you have time. If you run Ingress NGINX on anything reachable from
the internet, moving is the urgent item on your list. This command finds it:

```bash
kubectl get pods --all-namespaces --selector app.kubernetes.io/name=ingress-nginx
```

## How it works

![How one request passes through the Gateway API objects. A GatewayClass from the infrastructure provider names the controller. A visitor reaches the Gateway of the cluster operator, which checks port, host name and certificate. The HTTPRoute of the developers compares path and headers and sends the request to booking-v1, booking-v2 or the fares Service in another namespace.](images/request-path.png)

| Role | Writes | Decides |
|---|---|---|
| Infrastructure provider, for example your cloud | GatewayClass | Which software runs the entrances, and how |
| Cluster operator | Gateway | Ports, host names, certificates, who may attach routes |
| Developer | HTTPRoute | Which requests go to which of their Services |

These are roles, not people. In a small team one person plays all three. The split still pays, because
permissions (lesson 14) can now follow it.

### Install it

Gateway API is not part of Kubernetes itself. The project publishes the object types, and you choose an
**implementation**: the controller and proxies that carry them out. We use Envoy Gateway. The script
[addon.sh](addon.sh) installs both at pinned versions:

```bash
bash lessons/11-gateway-api/addon.sh install
kubectl get pods --namespace envoy-gateway-system
```

It does three things, which you could also type yourself:

```text
kubectl apply --server-side -f .../gateway-api/releases/download/v1.7.1/standard-install.yaml
kubectl apply --server-side -f .../gateway/releases/download/v1.10.1/envoy-gateway-crds.yaml
helm upgrade --install envoy-gateway oci://docker.io/envoyproxy/gateway-helm --version v1.10.1 ...
```

The last line uses **Helm**, a tool that installs prepared bundles of Kubernetes files (lesson 19).

The word `standard` in the first file name matters. The **standard channel** holds the parts with
stability promises, including GatewayClass, Gateway, HTTPRoute, GRPCRoute and ReferenceGrant. The
**experimental channel** adds parts that may still change. Start with standard.

> **About these versions.** At the end of 2026 the
> [Envoy Gateway compatibility table](https://gateway.envoyproxy.io/news/releases/matrix/) lists 1.10 as
> built with Gateway API 1.6.1 and tested up to Kubernetes 1.37. Everything in this lesson worked for us
> with Gateway API 1.7.1 on Kubernetes 1.38, and `verify.sh` checks it. "It worked in a lesson" is not a
> support statement: in production, use a combination from the table.

### Three teams, three namespaces

```bash
kubectl apply -f lessons/11-gateway-api/manifests/namespaces.yaml
kubectl config set-context --current --namespace lesson-11
kubectl apply -f lessons/11-gateway-api/manifests/class.yaml
kubectl apply -f lessons/11-gateway-api/manifests/gateway.yaml
kubectl apply -f lessons/11-gateway-api/manifests/booking.yaml
```

`lesson-11-edge` belongs to the operator, `lesson-11` to the booking team and `lesson-11-fares` to a
third team we meet later. The GatewayClass names a controller:

```yaml
kind: GatewayClass
metadata:
  name: lesson-11
spec:
  controllerName: gateway.envoyproxy.io/gatewayclass-controller
```

The Gateway in [manifests/gateway.yaml](manifests/gateway.yaml) opens one door:

```yaml
kind: Gateway
metadata:
  name: front-door
  namespace: lesson-11-edge
spec:
  gatewayClassName: lesson-11
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      hostname: "*.ferry.example"      # only these names
      allowedRoutes:
        namespaces:
          from: Selector               # only routes from namespaces with this label
          selector:
            matchLabels:
              front-door: "allowed"
```

Creating it starts real proxies, which takes a moment the first time:

```bash
kubectl -n lesson-11-edge wait --for=condition=Programmed gateway/front-door --timeout=240s
kubectl get gateway --all-namespaces
kubectl -n envoy-gateway-system get pods
```

```text
NAMESPACE        NAME         CLASS       ADDRESS      PROGRAMMED   AGE
lesson-11-edge   front-door   lesson-11   172.19.0.5   True         2m32s
```

`PROGRAMMED` is the column to look at. It means the proxies have the configuration and an address.

### Reach it from the dev container

In a cloud, a Gateway gets a load balancer with a public address. kind has none. Our first attempt left
the default settings alone, and this is where it stayed:

```text
NAMESPACE        NAME         CLASS       ADDRESS   PROGRAMMED   AGE
lesson-11-edge   front-door   lesson-11             False        48s

Programmed=False AddressNotAssigned No addresses have been assigned to the Gateway

NAME                                               TYPE           EXTERNAL-IP   PORT(S)
service/envoy-lesson-11-edge-front-door-a638911a   LoadBalancer   <pending>     80:31669/TCP
```

Nothing is broken there. The controller asked for a load balancer, and nobody was there to supply one.
That is why [manifests/class.yaml](manifests/class.yaml) also carries a settings object that asks for a
`NodePort` instead: a port opened on the cluster's machines. In kind those machines are containers that
the dev container can reach directly.

Two values tell you where to go, and a small helper saves typing:

```bash
address=$(kubectl -n lesson-11-edge get gateway front-door -o jsonpath='{.status.addresses[0].value}')
port() {
  kubectl -n envoy-gateway-system get service -l gateway.envoyproxy.io/owning-gateway-name=front-door \
    -o jsonpath="{.items[0].spec.ports[?(@.port==$1)].nodePort}"
}
visit() { curl -s --connect-to "::$address:$(port 80)" "$@"; }
```

`--connect-to` sends the request to that address while keeping the host name in the URL, so we do not
need real DNS for `ferry.example`.

Take the address from the Gateway, and do not pick any machine. We first tried another worker and got
nothing but timeouts. Envoy Gateway sets `externalTrafficPolicy: Local` on its Service, so only the
machine that runs the proxy answers:

```text
172.19.0.5   {"app":"booking", ... "version":"v1"}
172.19.0.6   curl: (28) Connection timed out after 3002 milliseconds
172.19.0.7   curl: (28) Connection timed out after 3001 milliseconds
```

The setting has a purpose: it saves an extra hop and keeps the visitor's own address visible.

## Route by host, header and path

The developers' part is [manifests/route.yaml](manifests/route.yaml):

```yaml
kind: HTTPRoute
metadata:
  name: booking
spec:
  parentRefs:
    - name: front-door                 # attach to this Gateway
      namespace: lesson-11-edge
  hostnames:
    - booking.ferry.example
  rules:
    - matches:                         # testers ask for the new version by header
        - headers:
            - name: x-preview
              value: "yes"
      backendRefs:
        - name: booking-v2
          port: 80
    - matches:                         # everybody else gets v1
        - path:
            type: PathPrefix
            value: /
      backendRefs:
        - name: booking-v1
          port: 80
```

```bash
kubectl apply -f lessons/11-gateway-api/manifests/route.yaml
sleep 3
visit http://booking.ferry.example/
visit -H 'x-preview: yes' http://booking.ferry.example/
visit -o /dev/null -w '%{http_code}\n' http://other.ferry.example/
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"booking-v1-cfb9c6c8d-4n2sk","version":"v1"}
{"app":"booking","greeting":"Welcome aboard","pod":"booking-v2-74cf7f6566-n8fmc","version":"v2"}
404
```

The new version is live for people who ask for it and invisible to everybody else. A host name nobody
claimed gets a 404 from the proxy; no Pod ever sees that request.

When several rules match, the more specific one wins, not the first one in the file. A longer path beats
a shorter one, and paths are compared before headers. You will see that with `/fares` below.

**Attachment works both ways.** The route names its Gateway, and the Gateway must accept the route. We
applied the same route from a namespace without the label:

```text
Accepted=False NotAllowedByListeners No listeners included by this parent ref allowed this attachment.
```

Without that check, anybody who can create a route could claim `booking.ferry.example`.

## Send a tenth of the traffic to v2

[manifests/canary.yaml](manifests/canary.yaml) gives the second rule two destinations with weights:

```yaml
      backendRefs:
        - name: booking-v1
          port: 80
          weight: 90
        - name: booking-v2
          port: 80
          weight: 10
```

Weights are proportions, not percentages: 9 and 1 mean the same. Apply it and count 1,000 answers.
`[1-1000]` makes curl repeat the request:

```bash
kubectl apply -f lessons/11-gateway-api/manifests/canary.yaml
sleep 3
visit "http://booking.ferry.example/?n=[1-1000]" | grep -o '"version":"v[12]"' | sort | uniq -c
```

| Measurement | v1 | v2 |
|---|---|---|
| 1,000 requests, first run | 901 | 99 |
| 1,000 requests, second run | 901 | 99 |
| 1,000 requests, third run | 900 | 100 |
| Ten batches of 20 requests | 16 to 19 | 1 to 4 |

Over a thousand requests the split is precise. Over twenty it swings between 5 and 20 percent. Do not
judge a canary by its first few requests.

The split is also **per request, not per person**. One visitor who loads ten pages will probably meet both
versions. That is fine for a service whose versions are compatible, and confusing for a redesigned
website. When people must stay on one side, route by a header or cookie instead of a weight.

## The canary that failed on purpose

Here is a question worth guessing before you read on. Ten percent of requests go to v2, and v2 has no
running Pods. What happens to those requests?

```bash
kubectl scale deployment booking-v2 --replicas=0
kubectl wait --for=delete pod -l version=v2 --timeout=60s
visit -o /dev/null -w '%{http_code}\n' "http://booking.ferry.example/?n=[1-1000]" | sort | uniq -c
```

```text
    902 200
     98 503
```

In four runs, 86 to 118 of 1,000 requests failed. Many people expect v1 to take over, because a Service (lesson 05) skips Pods that are not ready. It does,
but only among its **own** Pods. The weight sits one level higher, between Services, and it was an
instruction: send a tenth there. The proxy obeyed, found nobody, and returned an error. The route says so:

```bash
kubectl get httproute booking -o jsonpath='{range .status.parents[0].conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
```

```text
Accepted=True Accepted
BackendsAvailable=False EndpointsNotFound
ResolvedRefs=True ResolvedRefs
```

So the order of work matters. Raise the weight only after the new version is ready, and when you retire
a version, set its weight to 0 **before** you scale it down. Put v2 back now:

```bash
kubectl scale deployment booking-v2 --replicas=2
kubectl rollout status deployment booking-v2
```

## Serve HTTPS

The certificate belongs to the entrance, so it lives with the operator. For practice we sign one
ourselves. No browser trusts that; in production, use a tool such as cert-manager, which obtains and
renews real ones.

```bash
mkdir -p ~/ferry-tls
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=ferry.example" \
  -addext "subjectAltName=DNS:*.ferry.example" \
  -keyout ~/ferry-tls/tls.key -out ~/ferry-tls/tls.crt
kubectl apply -f lessons/11-gateway-api/manifests/gateway-tls.yaml
kubectl -n lesson-11-edge create secret tls ferry-tls --cert ~/ferry-tls/tls.crt --key ~/ferry-tls/tls.key
```

The new file adds a second listener with `protocol: HTTPS`, `port: 443` and:

```yaml
      tls:
        mode: Terminate
        certificateRefs:
          - name: ferry-tls
```

Between the last two commands, the Gateway reported exactly what was missing, and the HTTP listener kept
working:

```text
https  ResolvedRefs=False InvalidCertificateRef  Secret lesson-11-edge/ferry-tls does not exist.
```

Now call it, first as a stranger and then as someone who trusts our certificate:

```bash
sleep 5
curl -sS --connect-to "::$address:$(port 443)" https://booking.ferry.example/ || true
curl -sS --cacert ~/ferry-tls/tls.crt --connect-to "::$address:$(port 443)" https://booking.ferry.example/
```

```text
curl: (60) SSL certificate problem: self-signed certificate
{"app":"booking","greeting":"Welcome aboard","pod":"booking-v1-cfb9c6c8d-vtvmz","version":"v1"}
```

The app did not change. Encryption ends at the proxy, and from there to the Pod the traffic is plain HTTP
inside the cluster.

### Send plain HTTP visitors to HTTPS

[manifests/redirect.yaml](manifests/redirect.yaml) answers on the `http` door with a redirect. When we
applied it, nothing changed: visitors still got a 200. The booking route was attached to **both** doors
and matched the same requests equally well, and in a tie the older route wins. The fix is to tie the
booking route to one door with `sectionName`:

```bash
kubectl apply -f lessons/11-gateway-api/manifests/redirect.yaml
kubectl patch httproute booking --type json \
  -p '[{"op":"add","path":"/spec/parentRefs/0/sectionName","value":"https"}]'
sleep 3
visit -i http://booking.ferry.example/ | head -2
```

```text
HTTP/1.1 301 Moved Permanently
location: https://booking.ferry.example/
```

Undo it, so that the rest of the lesson can use plain HTTP:

```bash
kubectl delete -f lessons/11-gateway-api/manifests/redirect.yaml
kubectl apply -f lessons/11-gateway-api/manifests/canary.yaml
```

## Borrow a Service from another team

The fares team runs its own Service in `lesson-11-fares`. The booking team wants
`booking.ferry.example/fares` to show it. Their route,
[manifests/fares-route.yaml](manifests/fares-route.yaml), points across the namespace border, and also
strips `/fares` from the path, because the app behind it knows nothing about that prefix.

```bash
kubectl apply -f lessons/11-gateway-api/manifests/fares.yaml
kubectl -n lesson-11-fares rollout status deployment fares
kubectl apply -f lessons/11-gateway-api/manifests/fares-route.yaml
sleep 3
visit -o /dev/null -w '%{http_code}\n' http://booking.ferry.example/fares
```

```text
500

ResolvedRefs=False RefNotPermitted Backend ref to Service lesson-11-fares/fares not permitted by any ReferenceGrant.
```

A stranger must not be able to publish your Service to the internet by naming it. The owners say yes
with a **ReferenceGrant** in their own namespace:

```yaml
kind: ReferenceGrant
metadata:
  name: booking-may-use-fares
  namespace: lesson-11-fares           # the side that is being used gives permission
spec:
  from:
    - group: gateway.networking.k8s.io
      kind: HTTPRoute
      namespace: lesson-11
  to:
    - group: ""
      kind: Service
      name: fares
```

```bash
kubectl apply -f lessons/11-gateway-api/manifests/fares-grant.yaml
sleep 3
visit http://booking.ferry.example/fares
visit -H 'x-preview: yes' http://booking.ferry.example/fares
```

```text
{"app":"booking","greeting":"Fares start at 12","pod":"fares-7886d7475f-vgd62","version":"v1"}
{"app":"booking","greeting":"Fares start at 12","pod":"fares-7886d7475f-vgd62","version":"v1"}
```

The second request carries the preview header and still reaches fares: the longer path won. Two route
objects from different files share one host name without knowing about each other.

## Move from Ingress

The project maintains a converter, **ingress2gateway**. It only prints; it changes nothing.

```bash
machine=$(uname -m); [ "$machine" = aarch64 ] && machine=arm64
mkdir -p ~/ingress2gateway
curl -fsSL "https://github.com/kubernetes-sigs/ingress2gateway/releases/download/v1.2.0/ingress2gateway_Linux_$machine.tar.gz" \
  | tar xz -C ~/ingress2gateway
~/ingress2gateway/ingress2gateway print --providers=ingress-nginx \
  --input-file=lessons/11-gateway-api/manifests/old-ingress.yaml
```

From our two Ingress objects it produced one Gateway and two routes. The part that matters most:

```yaml
  rules:
  - backendRefs:
    - name: booking-v2
      port: 80
      weight: 10
    - name: booking-v1
      port: 80
      weight: 90
```

The annotations became real fields. It also added something we had not written: a second route that
redirects HTTP to HTTPS with status 308, because that is how Ingress NGINX behaves once a certificate is
set. This is the value of the tool, and the warning: an old controller had habits that nobody wrote down.
The output also names a GatewayClass called `nginx`, which you must replace with your own.

A careful move looks like this:

1. List what you have: Ingress objects, annotations, and any configuration snippets.
2. Convert, then read every line and every warning.
3. Run the Gateway **next to** the old controller. They do not disturb each other.
4. Test against the new address with the real host names, as we did with `--connect-to`.
5. Switch DNS, watch, and remove the old controller only when its traffic has gone.

## Design guidance

- **Give the entrance to operators and the routes to developers.** Put Gateways in their own namespace.
- **Always restrict `allowedRoutes`.** By default a listener accepts routes from its own namespace only.
  `from: All` lets every namespace claim host names on it.
- **Check the conditions, not only the answer.** `Accepted`, `ResolvedRefs` and `Programmed` name the
  problem in words.
- **Prefer standard fields to vendor extensions.** Limits, authentication and similar features often need
  an implementation's own objects. Each one ties you to it a little more.
- **Keep one version of the object types.** They belong to the whole cluster. Decide who upgrades them.

**When you need something else.** For traffic that is not HTTP, look at the other route types or a plain
`LoadBalancer` Service. For a single internal tool, `kubectl port-forward` is enough. If your Ingress
controller is maintained and does what you need, moving can wait. For retries and encryption between
services inside the cluster, look at a service mesh (lesson 16).

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Gateway stays `Programmed=False`, `AddressNotAssigned` | Nothing in the cluster provides load balancers | Use a node port, as here, or install one |
| 404 with an empty body | No route matches the host and path | Compare the host name; read the route's `Accepted` condition |
| 500 for one path only | `RefNotPermitted`: another namespace has not agreed | Ask its owners for a ReferenceGrant |
| 503 for a steady share of requests | One weighted destination has no ready Pods | Set its weight to 0, or start its Pods |
| A new route has no effect | An older route matches equally well | Make one more specific, or use `sectionName` |
| Timeouts on one machine, success on another | `externalTrafficPolicy: Local` | Use the address in the Gateway's status |
| `Installing CRDs with version before v1.7.0 is prohibited` | An installer brings older object types | Install them once, separately, as `addon.sh` does |
| `429 Too Many Requests` while pulling images | Docker Hub limits anonymous downloads | Wait for the limit to pass, or sign in |

## Break it, then fix it

The company buys the name `ferry-line.example`, and a colleague adds a route for it:

```bash
kubectl apply -f lessons/11-gateway-api/manifests/broken.yaml
sleep 3
visit -o /dev/null -w '%{http_code}\n' http://tickets.ferry-line.example/
```

It answers 404. The Service is fine and `kubectl get httproute` looks normal. Find the cause without
reading the Gateway file first. Who has to fix it, the developer or the operator?

<details>
<summary>Hint</summary>

`kubectl get httproute` hides the interesting part. Run `kubectl describe httproute tickets` and read the
conditions under `Status`.

</details>

<details>
<summary>Solution</summary>

The condition is `Accepted=False`, reason `NoMatchingListenerHostname`: the route asks for
`tickets.ferry-line.example`, and the only listeners are for `*.ferry.example`. The developer cannot fix
that alone, and that is intended. The operator adds a listener for the new name, or the developer uses a
name under `ferry.example`:

```bash
kubectl patch httproute tickets --type json \
  -p '[{"op":"replace","path":"/spec/hostnames","value":["tickets.ferry.example"]}]'
sleep 3
visit http://tickets.ferry.example/
```

</details>

## The story so far

Customers can now reach the booking service from outside, over HTTPS, and a new version can meet a tenth
of them before it meets everybody. What the cluster does not decide well yet is **where** the Pods run:
both copies of the service may share one machine. That is lesson 12.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Gateway API instead of Ingress | Checked fields, shared entrances, canaries | An add-on to install and upgrade |
| One shared Gateway | One address and one place for certificates | A mistake there affects everybody |
| One Gateway for each team | Independence, smaller blast radius | More proxies, addresses and cost |
| Weighted canary | Real traffic, small risk | Two versions to run; people may see both |
| TLS ends at the Gateway | Certificates in one place, simple apps | Plain traffic between proxy and Pod |

## Check yourself

**1. Is Ingress going away?**

<details>
<summary>Answer</summary>

The Ingress API is frozen: stable, supported, and no longer developed. What has gone is one popular
controller, Ingress NGINX, which was retired in March 2026 and gets no more security fixes.

</details>

**2. Why are there three kinds of object instead of one?**

<details>
<summary>Answer</summary>

Because three roles make different decisions. The provider chooses the software, the operator opens doors
and holds certificates, and developers route to their own Services. Separate objects can have separate
permissions.

</details>

**3. Your canary has weight 10 and its Pods crash. What do customers see?**

<details>
<summary>Answer</summary>

About one request in ten fails with a 503. Weights are not moved to the healthy version by themselves.
Set the weight to 0 first, then investigate.

</details>

**4. A route points at a Service in another namespace and visitors get a 500. What is missing, and who adds it?**

<details>
<summary>Answer</summary>

A ReferenceGrant in the namespace of the Service, added by the people who own it. If the route's side
could grant this to itself, it would protect nobody.

</details>

**5. You sent 20 requests and 4 reached the canary, although its weight is 10. Is something wrong?**

<details>
<summary>Answer</summary>

No. In our batches of 20 the canary got between 1 and 4 requests. Over 1,000 requests the split was within
one request of the target. Judge a share only over many requests.

</details>

## Key points

- The Ingress API is frozen but supported. The Ingress NGINX controller is retired and unpatched.
- GatewayClass, Gateway and HTTPRoute belong to provider, operator and developer.
- Attaching a route, and using another team's Service, both need the other side to agree.
- Weights split requests precisely over many requests, per request, and do not avoid broken versions.
- `Accepted`, `ResolvedRefs` and `Programmed` tell you what is wrong. Read them first.

## Clean up

Removal took between one and four minutes for us.

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-11 lesson-11-fares
kubectl delete gateway front-door -n lesson-11-edge
kubectl delete namespace lesson-11-edge
kubectl delete gatewayclass lesson-11
bash lessons/11-gateway-api/addon.sh remove
rm -r ~/ferry-tls ~/ingress2gateway
```

`addon.sh remove` deletes every Gateway in the cluster. Use it on the course cluster only.

To check everything in this lesson automatically: `bash lessons/11-gateway-api/verify.sh`

## Read more

- [Gateway API in the Kubernetes documentation](https://kubernetes.io/docs/concepts/services-networking/gateway/)
- [Ingress](https://kubernetes.io/docs/concepts/services-networking/ingress/) and [the retirement of Ingress NGINX](https://kubernetes.io/blog/2025/11/11/ingress-nginx-retirement/)
- [Gateway API guides](https://gateway-api.sigs.k8s.io/guides/) and [migrating from Ingress](https://gateway-api.sigs.k8s.io/guides/getting-started/migrating-from-ingress/)
