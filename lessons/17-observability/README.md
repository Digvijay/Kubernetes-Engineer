# 17. Observability: know what is happening, and what happened

[Previous: Network policy](../16-network-policy/README.md) | [Course home](../../README.md) | [Next: Troubleshooting](../18-troubleshooting/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04, 05 and 07; lesson 14 helps with the permissions

**After this lesson you can** say what each kind of evidence can and cannot tell you, find logs and know
when they are already gone, run a small Prometheus and ask it useful questions, write an alert that
fires when customers are affected, and explain where traces and dashboards fit.

## In plain words

Think of a weather station on a hill. It has a barometer, a thermometer and a rain gauge, and each
writes a number every few minutes. Nobody reads every number. But when a storm arrives, the keeper can
look back and see that the pressure had been falling for three hours. There is also a diary, where the
keeper writes what happened in words: "hail, broke the greenhouse". And there is one bell, wired to the
wind gauge, that wakes the keeper at night.

Each instrument answers a different question. The numbers show how much and since when. The diary says
what happened. The bell says get up now. A station with only a diary cannot show a trend. A station
whose bell rings for every gust is soon ignored. And if the diary is kept in a shed that blows away in
the storm, it is lost exactly when it is wanted.

Watching software works the same way. This lesson sets up the instruments and then tests them by
breaking things, because an instrument that you have never seen react is only a decoration.

## Words you will meet

| Word | Meaning |
|---|---|
| Observability | How well you can explain what a system is doing from what it reports |
| Log | A line that a program writes when something happens |
| Structured log | A log line with named fields, usually JSON, that a machine can filter |
| Metric | A number measured again and again over time, such as requests handled |
| Time series | One metric with one exact set of labels, and all its values over time |
| Scrape | Prometheus fetching the current metrics from one program over HTTP |
| Target | One address that Prometheus scrapes |
| PromQL | The query language of Prometheus |
| Event | A short note that Kubernetes itself records about an object |
| Trace | The path of one request through several services, with the time spent in each |
| Golden signals | Latency, traffic, errors and saturation: the four things to watch first |

## The problem

A customer writes: "I could not book at ten past two." It is now four o'clock. Every Pod is `Running`
and the website works.

What can you still find out? With what the course has set up so far, not much. `kubectl get` shows the
present, never the past. The Pod that failed may have been replaced, and its log went with it. Whether
one customer was affected or all of them, nobody can say.

You cannot collect evidence after the fact. You decide in advance what to record, where it is kept, and
for how long. That is what this lesson is about.

## How it works: four kinds of evidence

![Logs are a file on the node and go with the Pod. Events expire after about an hour. Prometheus scrapes the booking Pods and kube-state-metrics, keeps the numbers for six hours and evaluates the alert rules.](images/evidence.png)

| Evidence | Answers | Where it is, by default | How long it lasts |
|---|---|---|---|
| Logs | What did this program say? | A file on the node | As long as the Pod, or less if it writes a lot |
| Events | What did Kubernetes do to this object? | The cluster's database | About one hour |
| Metrics | How much, how often, since when? | Nowhere, until something collects them | As long as you configure |
| Traces | Where did this one request spend its time? | Nowhere, until the app sends them | As long as you configure |

Create the namespace and start everything this lesson uses:

```bash
kubectl create namespace lesson-17
kubectl config set-context --current --namespace lesson-17
cd lessons/17-observability/manifests
kubectl apply -f booking.yaml -f prometheus.yaml -f kube-state-metrics.yaml
kubectl rollout status deployment/prometheus
```

## Logs

A container should write its log to standard output, not to a file inside itself. The container runtime
catches what is written, and `kubectl logs` reads it back. The booking app writes **structured** logs,
one JSON object per line:

```bash
kubectl logs deployment/booking
```

```text
Found 3 pods, using pod/booking-597c55f4d-2rxf7
{"time":"2026-12-29T11:31:40.384167726Z","level":"INFO","msg":"listening","address":":8080","version":"v1"}
{"time":"2026-12-29T11:31:40.384575726Z","level":"INFO","msg":"ready","version":"v1","pod":"booking-597c55f4d-2rxf7"}
```

Read the first line too. There are three Pods and `kubectl` picked one, so this is a third of the
evidence. To read every copy, select by label.

JSON is less pleasant to read than a sentence, and much better to search. With `jq` you can ask for only
the warnings and errors, from all Pods:

```bash
kubectl logs -l app=booking --tail=-1 | jq -r 'select(.level != "INFO") | [.time, .level, .msg] | @tsv'
```

It prints nothing, because nothing has gone wrong yet. We change that in a moment. Without fields, the
same question needs a text search that breaks when somebody rewords a message. Give every line at least
a time, a level and a message. Never write passwords, tokens or personal data: logs are copied to more
places than you expect.

### Where the log really is

On the course cluster a node is a container, so we can look inside it:

```bash
docker exec ferry-worker ls /var/log/pods
```

There is one directory per Pod, and inside it one directory per container with files called `0.log`,
`1.log` and so on, one for each time the container was started. The runtime adds its own time and the
name of the stream in front of each line:

```text
2026-12-29T11:52:02.909107588Z stdout F {"time":"2026-12-29T11:52:02.908724488Z","level":"INFO","msg":"listening",...}
```

So a log is a file on one machine. Almost everything that goes wrong with logs follows from that.

### What survives, and what does not

The booking app can be told to stop answering its liveness check. Kubernetes then restarts the
container. We send the request from the Prometheus Pod, because it contains `wget`:

```bash
pod=$(kubectl get pod -l app=booking -o jsonpath='{.items[0].metadata.name}')
ip=$(kubectl get pod "$pod" -o jsonpath='{.status.podIP}')
kubectl exec deployment/prometheus -- wget -qO- --post-data= "http://$ip:8080/admin/hang"
sleep 2
kubectl logs -l app=booking --tail=-1 | jq -r 'select(.level != "INFO") | [.time, .level, .msg] | @tsv'
sleep 45
kubectl get pod "$pod"
kubectl logs "$pod"
```

The filter now finds the warning. But 45 seconds later the container is a new one, and its log holds
only two harmless lines. The reason for the restart is one step back:

```bash
kubectl logs "$pod" --previous
```

```text
{"time":"2026-12-29T11:52:02.908724488Z","level":"INFO","msg":"listening","address":":8080","version":"v1"}
{"time":"2026-12-29T11:52:02.909037488Z","level":"INFO","msg":"ready","version":"v1","pod":"booking-7cd49d4494-6xmx7"}
{"time":"2026-12-29T11:52:28.118819516Z","level":"WARN","msg":"liveness checks will now hang"}
{"time":"2026-12-29T11:52:57.389071716Z","level":"INFO","msg":"asked to stop, finishing open requests"}
{"time":"2026-12-29T11:52:57.389489316Z","level":"INFO","msg":"stopped cleanly"}
```

We did it a second time and listed the files on the node. There were still only two, now called `1.log`
and `2.log`. The first run's file had been removed. **Kubernetes keeps one previous container, not a
history.** In a crash loop the first crash, often the interesting one, is soon out of reach. (While a
container waits for its next start, `--previous` can fail with `unable to retrieve container logs`. Then
plain `kubectl logs` has what you need.)

Now delete the Pod and ask again:

```bash
kubectl delete pod "$pod"
kubectl logs "$pod"
```

```text
error: error from server (NotFound): pods "booking-7cd49d4494-6xmx7" not found in namespace "lesson-17"
```

The file stayed on the node for a short while and was then cleaned up. Every rollout deletes Pods, so
every rollout deletes logs.

### The Pod that wrote a million lines and has no log

One more way to lose logs surprised us. This Pod writes one and a half million short lines and then goes
quiet:

```bash
kubectl run chatty --image=registry.k8s.io/e2e-test-images/busybox:1.37.0-1 -- \
  sh -c 'yes "a line of log" | head -n 1500000; sleep 600'
kubectl wait --for=condition=Ready pod/chatty --timeout=60s
sleep 1;  kubectl logs chatty | wc -l
sleep 25; kubectl logs chatty | wc -l
```

```text
558518
0
```

Your first number will differ, and may already be small. The second is zero, from a Pod that is running
and healthy. On the node:

```text
-rw-r----- 1 root root    0 Dec 29 12:08 0.log
-rw-r----- 1 root root 1.9M Dec 29 12:07 0.log.20261229-120732.gz
-rw-r----- 1 root root 1.4M Dec 29 12:08 0.log.20261229-120748.gz
-rw-r----- 1 root root  27M Dec 29 12:08 0.log.20261229-120804
```

To protect the disk, the node starts a new file when a log passes 10 MiB and keeps at most five
(`containerLogMaxSize` and `containerLogMaxFiles`). `kubectl logs` only reads the newest file. Here the
newest file had just been created, and nothing was written to it since. So an empty answer from
`kubectl logs` does not mean "nothing was logged". Remove the Pod with
`kubectl delete pod chatty --now`.

### Keeping logs

Kubernetes has no built-in store for logs. The usual answer is an **agent** on every node, run as a
DaemonSet (lesson 10). It reads the files under `/var/log/pods` and sends the lines to a store that
lives longer than any Pod. Fluent Bit and the OpenTelemetry Collector are two common ones. We do not
install one here, because a log store is heavy. In a real cluster it is not optional.

## Events

Events are the diary that Kubernetes keeps about its own actions:

```bash
kubectl events --for "pod/$pod"
```

```text
LAST SEEN           TYPE      REASON      OBJECT                         MESSAGE
108s                Normal    Scheduled   Pod/booking-7cd49d4494-6xmx7   Successfully assigned lesson-17/booking-7cd49d4494-6xmx7 to ferry-worker
16s (x6 over 76s)   Warning   Unhealthy   Pod/booking-7cd49d4494-6xmx7   Liveness probe failed: Get "http://10.244.2.11:8080/healthz": context deadline exceeded (Client.Timeout exceeded while awaiting headers)
16s (x2 over 56s)   Normal    Killing     Pod/booking-7cd49d4494-6xmx7   Container booking failed liveness probe, will be restarted
6s                  Normal    Killing     Pod/booking-7cd49d4494-6xmx7   Stopping container booking
```

(Some lines are left out.) Repeated events are folded together, so `x6 over 76s` is six failures. More
important: we ran this **after** the Pod had been deleted. The logs were gone, but the events were not,
because they are separate objects in the cluster's database.

They do not stay there long. Each event is written with an expiry time. We asked the database how long
it had granted one of them:

```text
lease 12eda2c18ec5c42f granted with TTL(3660s), remaining(3550s)
```

About an hour, the default of the API server's `--event-ttl` setting. For the customer who writes at
four o'clock about ten past two, they are already gone.

## Metrics

A metric is a number with a name and labels. The booking app offers its metrics at `/metrics`, in plain
text:

```text
# TYPE booking_requests_total counter
booking_requests_total{version="v1"} 88
# TYPE booking_bookings gauge
booking_bookings 0
```

There are two types here. A **counter** only goes up, so its value means little by itself; how fast it
rises is what matters. A **gauge** goes up and down, like a thermometer. A third type, the
**histogram**, counts how many measurements fell into each range, and is the right one for response
times.

The app only knows its current numbers. Something has to come by regularly and write them down. That is
[Prometheus](https://prometheus.io/docs/introduction/overview/), which fetches these pages every few
seconds and stores what it finds.

### A small Prometheus

[manifests/prometheus.yaml](manifests/prometheus.yaml) runs version 3.17.0 as an ordinary Deployment,
without an operator or a chart, so that you can read all of it. The heart is its configuration:

```yaml
scrape_configs:
  - job_name: booking
    kubernetes_sd_configs:
      - role: pod                  # ask the Kubernetes API for Pods
        namespaces:
          own_namespace: true      # only in this namespace
    relabel_configs:
      - source_labels: [__meta_kubernetes_pod_label_app]
        regex: booking
        action: keep               # keep Pods with the label app=booking
      - source_labels: [__meta_kubernetes_pod_name]
        target_label: pod          # store the Pod name as a label
```

There are no addresses in it. Pods come and go, so Prometheus asks the Kubernetes API which ones exist
and keeps the list current. This is **service discovery**. It needs permission to read Pods, which the
file grants with a Role for this namespace only, rather than for the whole cluster.

Why does it talk to each Pod and not to the Service? A Service would send each scrape to a different
Pod, and three separate counters would be recorded as one that jumps up and down.

It is small: 65 to 130 MB of memory, depending on how and when you measure, for 1,100 to 1,400 time
series. Data is kept for six hours in temporary storage, so it disappears with the Pod. For real use,
give it a volume (lesson 09).

### Asking questions

You can type queries into the web page (`kubectl port-forward service/prometheus 9090`, then open
`http://localhost:9090`) or run them in the terminal. A small helper saves typing:

```bash
prom() { kubectl exec deployment/prometheus -- promtool query instant http://localhost:9090 "$1"; }
prom 'up{job="booking"}'
```

```text
up{instance="10.244.2.2:8080", job="booking", pod="booking-597c55f4d-2rxf7"} => 1 @[1798544119.383]
up{instance="10.244.1.2:8080", job="booking", pod="booking-597c55f4d-wkkrb"} => 1 @[1798544119.383]
up{instance="10.244.2.3:8080", job="booking", pod="booking-597c55f4d-5f4h7"} => 1 @[1798544119.383]
```

`up` is written by Prometheus itself for every target: 1 if the last scrape worked, 0 if not. More
queries that earn their keep:

| Question | Query |
|---|---|
| How many requests a second, in total? | `sum(rate(booking_requests_total[1m]))` |
| Is the load spread evenly? | `sum by (pod) (rate(booking_requests_total[1m]))` |
| Which version is handling it? | `sum by (version) (rate(booking_requests_total[1m]))` |
| Which containers restarted in the last 10 minutes? | `increase(kube_pod_container_status_restarts_total[10m]) > 0` |

`rate(...[1m])` means "how fast did this counter rise, per second, over the last minute". It also
handles restarts. When a container restarts, its counter begins again at zero. Here are the samples
around one:

```text
370 @[1798545307.461]
380 @[1798545312.461]
7 @[1798545322.461]
18 @[1798545327.461]
```

`rate` and `increase` see that a counter fell, conclude that it was reset, and carry on from there. A
plain subtraction would report minus 362 requests. So always apply `rate` to a counter, and apply it
**before** `sum`: once the counters are added together, a single reset can no longer be recognised.

Notice also the ten seconds between the second and third sample. Whatever was counted after the last
scrape and before the restart is lost. Metrics are for trends, not for invoices.

### kube-state-metrics: the cluster as numbers

The booking app cannot say that there should be three copies and there are two. The Kubernetes API
knows, and **kube-state-metrics** is a small program from the Kubernetes project that watches the API
and republishes what it sees as metrics:

```text
kube_deployment_status_replicas_available{deployment="booking", namespace="lesson-17", ...} => 3
```

[Ours](manifests/kube-state-metrics.yaml) is limited to Pods and Deployments in this namespace and uses
15 MB. It reports the **state** of objects. It does not report how much CPU or memory they use; that
comes from the kubelet on each node.

## The numbers looked fine

Now the experiment that this lesson is built around. We asked for the request rate in four situations:

| Situation | `sum(rate(booking_requests_total[1m]))` |
|---|---|
| No customers at all | 1.5 per second |
| One busy customer, everything works | 6.2 per second |
| The same customer, **every request fails** with 404 | 6.2 per second |
| No Pod is ready, every customer is refused | 1.4 per second, and still counting |

(The last one was measured over 30 seconds.) Look at the first and the last row: a service with no
customers and a service that turns every customer away look the same.

Where do 1.5 requests a second come from, without customers? Each Pod is asked for its readiness every
five seconds, its liveness every ten, and its metrics every five. That is 0.5 per second for each Pod,
and there are three. **The app counts the instruments that watch it.** And in the third row the counter
says how many requests were handled, never how they ended.

A useful request metric has a label for the result and leaves out health checks. It could look like
this:

```text
http_requests_total{route="/bookings", method="POST", code="201"}
```

With that, the share of failing requests becomes a simple division.

## Alerts: which one woke us up?

An alert is a query that should normally return nothing. When it returns something for long enough
(`for:`), the alert **fires**. Our [prometheus.yaml](manifests/prometheus.yaml) contains three that all
sound reasonable:

```yaml
- alert: BookingTargetDown
  expr: up{job="booking"} == 0
- alert: BookingAllTargetsGone
  expr: absent(up{job="booking"} == 1)
- alert: BookingUnavailable
  expr: kube_deployment_status_replicas_available{deployment="booking"} == 0
```

Then we caused two complete outages. In the first, we told every Pod to report "not ready", so the
Service had nowhere to send requests. In the second, we scaled the Deployment to zero. Customers could
not book in either case.

| Alert | All Pods not ready | Scaled to zero |
|---|---|---|
| `up == 0` | silent | silent |
| `absent(up == 1)` | silent | fires |
| No available replicas | fires | fires |

The first alert that most people write, "tell me when `up` is 0", said nothing in either outage.

- **With Pods running but not ready, `up` was 1 for all three.** Prometheus scrapes each Pod directly
  and does not care about readiness. The Service does. Prometheus and your customers use different
  doors.
- **With no Pods there are no targets, so there is no `up` at all.** A comparison with zero needs
  something to compare. An empty result is not zero, and an alert on an empty result never fires.
  `absent()` exists for this: it returns 1 when the query inside finds nothing. (While the last Pods shut
  down, one scrape can fail, so `up == 0` may fire for a moment. Then it goes quiet, with the outage still on.)

You can repeat the first outage. The loop tells every Pod to report "not ready":

```bash
kubectl apply -f customer.yaml
kubectl rollout status deployment/customer
for ip in $(kubectl get pod -l app=booking -o jsonpath='{.items[*].status.podIP}'); do
  kubectl exec deployment/customer -- wget -qO- --post-data= "http://$ip:8080/admin/ready?value=false"
done
sleep 40; prom 'ALERTS'
kubectl rollout restart deployment/booking        # back to normal
```

### Alert on symptoms

A **symptom** is something a customer notices: bookings fail, or are slow. A **cause** may lead to it: a
Pod restarted, a disk is 80% full. Kubernetes repairs many causes without help, so an alert on each of
them teaches people to ignore the bell.

- **Wake a person** only for symptoms that need action now.
- **Put causes on a dashboard,** or in a ticket for the morning. They help to explain an alert.
- **Add `for:`** so that a short dip during a rollout does not count. Longer means calmer and later.
- **Test every alert** by causing the failure once. Before this experiment, we would have trusted
  `up == 0`.

The best symptom alert would use the customer's own result: the share of failed requests, or a client
that makes a test booking every minute. "No replicas available" is the nearest that our app can offer,
and it still misses the case where all requests fail with 404.

Prometheus decides that an alert fires. Sending the message is the job of a separate program,
Alertmanager, which is not part of this lesson.

## Traces

When a booking passes through a website, a booking service and a payment service, and takes four
seconds, no single log shows where the time went.

A **trace** follows that one request. Each piece of work is a **span** with a start, an end and a
parent. The first service invents a trace identifier and passes it along in the HTTP header
`traceparent`. A tracing store puts all spans back together as one picture.

**OpenTelemetry** is the common standard for producing this data: libraries for most languages, one
protocol (OTLP) for sending it, and a **Collector** that receives, filters and forwards it. You
instrument the code once and can change the store later.

Every service in the chain must pass the header on, because one that does not cuts the trace in two.
Storing every trace is expensive, so most teams keep a sample. Kubernetes itself can send traces too:
this is stable for the API server and the kubelet since 1.34. The course app has no tracing, as it is a
single service and there is nothing to follow.

## Dashboards

A dashboard is a page of saved queries, often made with Grafana. Put the symptoms at the top and the
state of the cluster below them. It does not replace an alert, because nobody is looking at the moment
that matters. Keep its definition in Git next to the application (lesson 20), or it will be lost with
the server that shows it.

## What to watch first

Start with the four golden signals, a list that comes from
[Google's book on site reliability](https://sre.google/sre-book/monitoring-distributed-systems/). Here
is how far the booking service gets:

| Signal | Question | What we have | What is missing |
|---|---|---|---|
| Latency | How long does a request take? | Nothing | A histogram of response times |
| Traffic | How much is asked of it? | `booking_requests_total` | Health checks should not count |
| Errors | How many requests fail? | Nothing | A label with the result code |
| Saturation | How full is it? | CPU and memory from the kubelet | A limit to compare with (lesson 08) |

Two of the four are missing completely, which makes a good first ticket.

## Design guidance

- **Log to standard output, as JSON.** Do not manage log files inside a container.
- **Count results, not only requests,** and measure time with histograms.
- **Keep label values few.** Every combination of labels is its own time series in memory. A `version`
  label is fine. A customer number as a label creates one series per customer, and can bring Prometheus
  down.
- **Give Prometheus the least access** that works. A Role per namespace is enough for scraping one
  team's Pods.
- **Watch the watcher.** Prometheus goes down with its cluster. Check it from outside.

### When a small Prometheus is the wrong choice

One Prometheus with a hand-written file suits one team and a few dozen Pods. With many teams, the
Prometheus Operator lets each of them add targets as Kubernetes objects. A managed service saves you
storage and upgrades. PromQL and alerts stay the same in all three.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `kubectl logs` shows a healthy start after a crash | You are reading the new container | Add `--previous` |
| `kubectl logs` is empty, but the app is busy | The log was just rotated | Read the files on the node, or your log store |
| An outage, and `up == 0` never fired | No target means no series; a Pod that is not ready is still scraped | Alert on symptoms, use `absent()` |
| The request graph is busy at night | Health checks and scrapes are counted | Exclude them in the app |
| Prometheus ignores your configuration change | It read the file when it started | Restart it, or trigger a reload |
| `rate()` returns nothing | The time window holds fewer than two samples | Use a window of at least four scrape intervals |

## Break it, then fix it

Someone has "tidied up" the Prometheus configuration:

```bash
kubectl apply -f broken.yaml
kubectl rollout restart deployment/prometheus
kubectl rollout status deployment/prometheus
kubectl apply -f customer.yaml
sleep 40; prom 'ALERTS'
```

`BookingAllTargetsGone` is firing, so it seems that the booking service has disappeared. Yet the
customer is served, and `kubectl get pods` looks perfect. Find out what is wrong, and fix it.

<details>
<summary>Hint</summary>

An alert is only as good as its data. Look for the booking Pods in `prom 'up'`. Then open the service
discovery page in the Prometheus web interface (`http://localhost:9090/service-discovery`) and see what
happened to the Pods that were found.

</details>

<details>
<summary>Solution</summary>

`up` lists Prometheus and kube-state-metrics, but no booking Pod. Service discovery did find all the
Pods and then dropped every one of them. The `keep` rule now looks at the label
`app.kubernetes.io/name`, and our Pods only have the label `app`. A label that does not exist counts as
empty text, empty text does not match `booking`, and no error is reported anywhere.

Compare the two files, then go back to the good one:

```bash
diff prometheus.yaml broken.yaml | head -8
kubectl apply -f prometheus.yaml
kubectl rollout restart deployment/prometheus
```

The lesson behind it: `absent()` tells you that the measurement is missing. Either the service is gone
**or** the instrument is broken. That is a good reason to let `BookingUnavailable`, which uses a second
source, be the one that wakes people. It stayed silent here, and it was right.

</details>

## The story so far

The booking service now has instruments. You can see its traffic, look back six hours, and be told when
no copy can serve customers. You also know its blind spots: it does not count errors or measure time,
and its logs still vanish with its Pods. Lesson 18 uses all of this evidence to find out why something
is broken.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Scrape more often | Finer detail, faster alerts | More storage and more load on the app |
| Longer retention | You can compare with last month | Disk and memory |
| More labels | More precise questions | Many more time series |
| Alert after a longer `for:` | Fewer false alarms | You hear about it later |

## Check yourself

**1. A container has restarted twice. How many of its logs can `kubectl logs` show you?**

<details>
<summary>Answer</summary>

Two: the current one, and with `--previous` the one before. The node removed the file of the first run
when the second restart happened. Older logs exist only if an agent sent them elsewhere.

</details>

**2. All your Pods are gone. Why does an alert on `up{job="booking"} == 0` stay silent?**

<details>
<summary>Answer</summary>

`up` exists per target. No Pods means no targets, so the query returns nothing, and an alert needs a
result to fire. Use `absent()`, or a metric from another source such as kube-state-metrics.

</details>

**3. Why take the `rate` of each counter first, and the `sum` afterwards?**

<details>
<summary>Answer</summary>

`rate` recognises a restart because one counter suddenly falls. After adding several counters together,
the fall of one is hidden in the total or looks like a reset of everything, and the result is wrong.

</details>

**4. Which of these should wake someone up: a Pod restarted, a node is gone, 5% of bookings fail?**

<details>
<summary>Answer</summary>

The failing bookings, because customers notice them and somebody has to act. Kubernetes deals with a
restarted Pod and, if you run enough replicas, with a lost node. Record both, and look at them when you
investigate the symptom.

</details>

## Key points

- Decide what to record before you need it. Evidence cannot be collected afterwards.
- A log is a file on one node. It goes with the Pod, and a busy Pod can lose it sooner.
- Events outlive a Pod, but only for about an hour.
- Use `rate` on counters, then `sum`.
- An empty result is not zero. Alerts on missing data need `absent()` or a second source.
- Being scraped and serving customers are different things. Alert on what customers feel, and test the
  alert.

## Clean up

```bash
cd ../../..
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-17
```

To check everything in this lesson automatically: `bash lessons/17-observability/verify.sh`

## Read more

- [Logging architecture](https://kubernetes.io/docs/concepts/cluster-administration/logging/)
- [Metrics for Kubernetes object states](https://kubernetes.io/docs/concepts/cluster-administration/kube-state-metrics/)
- [Traces for Kubernetes system components](https://kubernetes.io/docs/concepts/cluster-administration/system-traces/)
- Prometheus:
  [alerting rules](https://prometheus.io/docs/prometheus/latest/configuration/alerting_rules/) and
  [alerting practices](https://prometheus.io/docs/practices/alerting/)
- [OpenTelemetry concepts](https://opentelemetry.io/docs/concepts/)
