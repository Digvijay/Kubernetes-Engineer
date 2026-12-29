# 01. Why Kubernetes: describe the result, not the steps

[Course home](../../README.md) | [Next: Cluster anatomy](../02-cluster-anatomy/README.md)

**Time:** 60 minutes | **Runs on:** the course cluster | **You need:** nothing yet, not even container experience

**After this lesson you can** explain what an image and a container are, say what containers solve and
what they leave to you, describe what Kubernetes adds, judge when you do not need it, and start, inspect
and repair your first application with `kubectl`.

**How to follow along:** run every command in this course from the top folder of the repository, unless a
lesson says otherwise. The output is real, but long lines and extra columns are cut. Your names, addresses
and times will differ from ours.

## In plain words

Picture a packet of bean seeds. The packet holds everything the plant needs to become that plant. Sow it
in your garden or in a friend's allotment and you get the same beans. Sow it ten times and you get ten
plants. The packet itself never changes.

Now one plant is eaten by slugs. The packet does not help: it cannot notice, and it cannot sow itself
again. Somebody has to walk past, see the gap and fill it.

So the allotment society hires a head gardener. You do not give her a list of chores. You pin a plan to
the shed door: *two rows of beans, always*. Every day she compares the plan with the soil. A gap? She
sows. Three rows? She pulls one out. You change the plan, and she makes the ground match it.

The seed packet is an **image**. Each plant is a **container**. The head gardener is **Kubernetes**, and
the plan on the door is the most important idea in this course.

## Words you will meet

| Word | Meaning |
|---|---|
| Image | A read-only package holding a program and every file it needs to run |
| Container | A running copy of an image, kept apart from the other programs on the machine |
| Cluster | A group of machines that Kubernetes manages as one |
| Node | One machine in the cluster |
| Pod | The smallest thing Kubernetes runs: one container, or a few that belong together |
| Deployment | A written request to keep a number of identical Pods running |
| Desired state | The result you asked for, as opposed to what is running right now |
| `kubectl` | The command line tool that talks to a cluster |
| YAML | A plain text format for settings; Kubernetes files are usually written in it |

## The problem

A ferry company has a small booking service. It works on the developer's laptop. On the test machine it
does not start, because a library there has a different version. Someone fixes that by hand. Months later
the production machine is replaced, and nobody remembers what was changed.

That is the first problem: **a program depends on its surroundings**, and surroundings differ.

The second problem arrives when people rely on the service. It crashes at night and stays down until
somebody wakes up. The machine needs an update, so bookings stop. The summer season needs four copies
instead of one, so someone has to decide which machine has room for each. None of this is about the
program. It is about **keeping it running**.

Containers solve the first problem. Kubernetes is an answer to the second.

## How it works

### An image is the program, packed

An **image** is a package. It contains the program and all the files it needs: libraries, settings,
certificates. You build it once, give it a name and a version, and then you never change it. A new
version of the program is a new image.

A **container** is what you get when you start an image: a running program with its own view of the
machine.

![Step 1: your program and every file it needs. Step 2: they are packed into one image, ferry/booking:v1, 8.2 MB. Step 3: the same image is started as a container on your laptop, on a test machine and in production.](images/image-to-containers.png)

The course has a small booking service, already built as an image in two versions:

```bash
docker images ferry/booking
```

```text
IMAGE              ID             DISK USAGE   CONTENT SIZE
ferry/booking:v1   fec1ef3360c4        8.2MB         2.42MB
ferry/booking:v2   6f6ea8f8cf8e        8.2MB         2.42MB
```

The full name is `ferry/booking:v1`. The part after the colon is the **tag**, and it usually says which
version this is. Start one container and ask it something:

```bash
docker run --detach --name one --publish 18080:8080 ferry/booking:v1
curl http://localhost:18080
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"4fd81c01c038","version":"v1"}
```

`--publish 18080:8080` connects port 18080 on your machine to port 8080 inside the container. The `pod`
field is the host name the program sees. It thinks its machine is called `4fd81c01c038`. Start a second
container from the same image, and it gets a different name, a different address and its own files:

```bash
docker run --detach --name two --publish 18081:8080 ferry/booking:v1
```

### A container is not a small computer

People often picture a container as a tiny virtual machine. It is less than that, which is why it is so
quick to start. A **virtual machine** contains a complete operating system with its own **kernel**, the
core that controls the hardware. A container has no kernel of its own. It is an ordinary process on the
machine that runs it, and the kernel limits what that process can see.

You can check this. Ask for the kernel version outside a container, then inside one:

```bash
uname -r
docker run --rm registry.k8s.io/e2e-test-images/busybox:1.37.0-1 uname -r
```

```text
6.18.64.2-microsoft-standard-WSL2
6.18.64.2-microsoft-standard-WSL2
```

It is the same one. Two practical consequences follow. Containers are light: our service uses about
3 MiB of memory when idle. And the wall between two containers is thinner than the wall between two
virtual machines, because they share a kernel. Lesson 15 returns to that.

### What a container does not do for you

Containers remove "it works on my machine". They do not remove the second problem. Make a booking, then
delete the container and start a new one from the same image:

```bash
curl -X POST "http://localhost:18080/bookings?name=Ana"
curl http://localhost:18080/bookings
docker rm --force one
docker run --detach --name one --publish 18080:8080 ferry/booking:v1
curl http://localhost:18080/bookings
```

```text
{"booked":"Ana","pod":"87e0cb40bf36"}
[{"name":"Ana","at":"2026-12-29T12:12:49.565233758Z"}]
one
[]
```

Ana's booking is gone. It lived inside the container, and a new container starts from the image, which
never heard of Ana. Next, kill a container and look five seconds later:

```bash
docker kill one
sleep 5
docker ps --all --filter name=one --filter name=two --format "table {{.Names}}\t{{.Status}}"
```

```text
NAMES       STATUS
one         Exited (137) 5 seconds ago
two         Up 13 seconds
```

It stays dead. To be fair to Docker, it has an answer for this one: started with
`--restart unless-stopped`, our container was running again within three seconds of a crash. What Docker
on one machine cannot do is survive the loss of that machine, spread copies over several machines, or
give those copies one shared address. For those you need something that looks after a group of machines.

| Question | Container alone | Kubernetes |
|---|---|---|
| Same program everywhere? | Yes | Yes, it runs containers |
| Restart after a crash? | Yes, if you ask | Yes |
| Replace copies when a machine dies? | No | Yes |
| Choose a machine with room? | No, you choose | Yes |
| One stable address for many copies? | No | Yes |
| Replace a version without an outage? | No, you script it | Yes, with your help (lesson 04) |
| Keep data? | Only with extra setup | Only with extra setup (lesson 09) |

## Instructions versus desired state

`docker run` is an **instruction**: do this now. Once it has run, it is over. Nobody remembers that you
wanted that container, so nobody notices when it is gone.

Kubernetes works from a **desired state**. You hand in a description of the result, it is stored, and
from then on it is compared with reality, again and again.

![A loop. Step 1: you write the result, two copies of booking. Step 2: Kubernetes stores it as the desired state. Step 3: it compares it with what is running. Step 4 is one of two endings: they match and there is nothing to do, or they differ and Kubernetes corrects it. Either way it returns to step 3.](images/desired-state.png)

The difference shows most clearly when you repeat yourself. We sent the same file twice as an
instruction (`create`), and then twice as a desired state (`apply`):

```text
deployment.apps/booking created
Error from server (AlreadyExists): error when creating "booking.yaml": deployments.apps "booking" already exists
```

```text
deployment.apps/booking created
deployment.apps/booking unchanged
```

"Create it" fails the second time. "It should look like this" is simply already true. That makes a file
safe to apply again after a mistake, from a script, or by a colleague who is not sure whether it was
done. You can also keep the file in Git and see who changed the plan, and why.

## What Kubernetes does for you

Kubernetes is open source software, published by Google in 2014 and now maintained by a large community.
The name is Greek for helmsman, and people often shorten it to K8s because there are eight letters
between the K and the s. Given a group of machines and a description, it will:

- **place** each copy on a machine with room for it (lessons 08 and 12);
- **repair**, by restarting crashed containers and replacing lost Pods (lessons 03, 04 and 07);
- **connect**, by giving a changing set of Pods one stable name (lesson 05);
- **replace versions** step by step, and go back when you ask (lesson 04);
- **scale** the number of copies up and down (lesson 13);
- **attach** settings, passwords and disks (lessons 06 and 09).

It is just as useful to know what it leaves out. Kubernetes does not build your program or your image. It
does not bring a database, a message queue or a monitoring dashboard. And it cannot make a program
reliable that loses data when it is stopped. It will restart that program faithfully, and faithfully lose
the data again.

## The course cluster

A **cluster** is a group of machines managed as one, and each machine is a **node**. A real cluster has
separate physical or virtual machines. The course uses [kind](https://kind.sigs.k8s.io/), which imitates
machines with containers so that everything fits on your computer. The Kubernetes inside is the real
software, version 1.38.

If the cluster is not running yet, this creates it. The first run takes a few minutes:

```bash
bash cluster/up.sh
kubectl get nodes
```

```text
NAME                  STATUS   ROLES           AGE   VERSION
ferry-control-plane   Ready    control-plane   82s   v1.38.0
ferry-worker          Ready    <none>          61s   v1.38.0
ferry-worker2         Ready    <none>          61s   v1.38.0
```

Three nodes. The **control plane** makes the decisions, and the two **workers** run your programs. Lesson
02 opens them up.

`kubectl` is the program you will use to talk to the cluster. Nearly every command has the same shape: a
verb, a kind of thing, and sometimes a name. `kubectl get nodes` reads as "show me the nodes".

### Your first application

This is [manifests/booking.yaml](manifests/booking.yaml), our plan for the shed door. A file like this is
called a **manifest**:

```yaml
apiVersion: apps/v1            # which version of which part of the Kubernetes API
kind: Deployment               # what kind of thing this is
metadata:
  name: booking                # what we call it
spec:                          # the result we want
  replicas: 2                  # two copies
  selector:
    matchLabels:
      app: booking             # how to recognise our copies
  template:                    # what one copy looks like
    metadata:
      labels:
        app: booking
    spec:
      containers:
        - name: booking
          image: ferry/booking:v1
```

Do not try to memorise it. Read it as a sentence: *I want two copies of `ferry/booking:v1`, labelled
`booking`.* Indentation matters in YAML. It shows what belongs to what.

Make a namespace, which is a folder for your things, step into it, and hand over the plan:

```bash
kubectl create namespace lesson-01
kubectl config set-context --current --namespace lesson-01
kubectl apply -f lessons/01-why-kubernetes/manifests/booking.yaml
kubectl rollout status deployment/booking
kubectl get pods -o wide
```

```text
NAME                      READY   STATUS    RESTARTS   AGE   IP            NODE
booking-cf4467bc5-j4mkg   1/1     Running   0          3s    10.244.2.44   ferry-worker2
booking-cf4467bc5-nmtx4   1/1     Running   0          3s    10.244.1.33   ferry-worker
```

You never said which machine to use. Kubernetes chose two different ones. Each line is a **Pod**, the
wrapper Kubernetes puts around your container (lesson 03).

Read what the program printed, then open a tunnel to it. The second command keeps running:

```bash
kubectl logs deployment/booking
kubectl port-forward deployment/booking 8089:8080
```

Talk to it from another terminal, then stop the tunnel with Ctrl+C:

```bash
curl http://localhost:8089
```

```text
{"app":"booking","greeting":"Welcome aboard","pod":"booking-cf4467bc5-j4mkg","version":"v1"}
```

Now be the slug. Delete one Pod, using a name from your own list, and look straight away:

```bash
kubectl delete pod booking-cf4467bc5-j4mkg
kubectl get pods
```

```text
NAME                      READY   STATUS    RESTARTS   AGE
booking-cf4467bc5-g6t9l   1/1     Running   0          1s
booking-cf4467bc5-nmtx4   1/1     Running   0          13s
```

There are still two. `g6t9l` is new, and for a moment it may say `ContainerCreating`. You broke something, and the plan on the door put it right.

These five commands answer most beginner questions:

| Command | The question it answers |
|---|---|
| `kubectl get pods` | What is running? |
| `kubectl describe pod NAME` | What happened to it? Read the events at the end |
| `kubectl logs NAME` | What did the program print? |
| `kubectl apply -f FILE` | Make reality match this file |
| `kubectl delete -f FILE` | Remove what this file describes |

## What surprised us: six minutes, and a big bill for a small app

Two measurements on the course cluster are worth knowing before you fall in love.

**A lost machine is not replaced at once.** We ran three copies on two workers, two of them on the same
machine, and froze that machine without warning. One client kept sending requests:

| Time after the freeze | What Kubernetes did | What the client saw |
|---|---|---|
| 0 seconds | Nothing yet | Many requests time out |
| 48 seconds | Marked the machine `NotReady`, stopped sending it traffic | Failures stop |
| 346 seconds | Started two replacement Pods on the other machine | All good |

We ran it a second time and saw the same steps at 52 and 352 seconds. Kubernetes cannot know
whether a silent machine is dead or only slow to answer, so it waits before it calls it unhealthy, and
then gives it five more minutes before it moves the Pods. All that time `kubectl get pods` showed the
Pods on the dead machine as `Running`, because nobody was there to report otherwise. The waiting time can
be shortened (lesson 12). The lesson for today is that "self-healing" has a clock, and that a second copy
on another machine is what carries you through.

**An empty cluster is not free.** With no application running, our three nodes together used about
1,440 MiB of memory and roughly a third of a CPU core. The booking service itself needs 3 MiB. For one
small app, the thing that looks after it is more than 400 times heavier than the app. That is a fair price
for fifty services and a poor one for a single website, which brings us to an honest question.

## When not to use Kubernetes

Kubernetes earns its keep when several of these are true: you run many services, more than one team ships
them, you need them to survive a lost machine, or you must run the same way in different places. If none
of them is true, something simpler will probably serve you better.

| Your situation | Consider | What you avoid |
|---|---|---|
| One small app, some downtime is fine | One virtual machine with Docker and a restart policy, or Docker Compose for a few containers | Learning and running a cluster |
| A website or API, and you want to ship code | An application platform, such as Azure App Service | Machines and containers altogether |
| A few containers that should scale, no wish to run a cluster | A managed container service, such as Azure Container Apps | The cluster, while keeping your images |
| Short tasks started by an event | A functions service, such as Azure Functions | Paying for idle copies |
| You need Kubernetes, but not the job of running its control plane | Managed Kubernetes, such as AKS (lesson 24) | Operating the control plane |

Two reasons that are not good enough on their own: "everyone uses it" and "we may need to scale one day".
An image runs in all of these places. If you start simple and package your app as a container, moving to
Kubernetes later is mostly a matter of writing manifests. The reverse, running a cluster that only two
people understand, is a harder position to leave.

And one cost that no table shows: somebody has to look after the cluster. It needs an upgrade several
times a year, as the next section explains.

## Releases, and what alpha, beta and stable mean

A Kubernetes version has three numbers. In 1.38.0, **38** is the minor version, which brings features, and
**0** is the patch version, which brings fixes. There were three minor releases in 2026: 1.36, 1.37 and
1.38, the last on 16 December. Each one is supported for about fourteen months. Version 1.38 reaches its
end of life on 28 February 2028. After that it gets no more security fixes, so standing still is not an
option. Lesson 21 is about upgrading calmly.

Keep `kubectl` within one minor version of the cluster. Check both with `kubectl version`.

New features arrive in stages, and the stage tells you how much to rely on them:

| Stage | Switched on? | What it means for you |
|---|---|---|
| Alpha | No, you must opt in | May have bugs, may change or vanish without notice. Only for clusters you can throw away |
| Beta | Features usually yes, new API versions no | Well tested, but details may still change. Read the release notes before each upgrade |
| Stable, also called GA | Yes | Safe to build on |

You can see this on the cluster itself. The API server publishes the state of every feature switch:

```bash
kubectl get --raw /metrics | grep ^kubernetes_feature_enabled | grep -o 'stage=.*' | sort | uniq -c
```

It counts the switches that are on (`1`) and off (`0`) in each stage. For alpha and beta, our 1.38.0
cluster gives:

| Stage | On | Off |
|---|---|---|
| Alpha | 0 | 59 |
| Beta | 110 | 16 |

The stage also appears in the first line of a manifest. `apps/v1` is stable. A name with `alpha` or `beta`
in it, such as `v1beta1`, is not. Run `kubectl api-versions` and you will not find a single one on the
course cluster: new beta API versions are off unless an administrator turns them on. When this course uses
a feature that is not stable, it says so.

## Design guidance

- **Name the problem first.** "We need to survive a lost machine" is a reason. "We need Kubernetes" is
  not.
- **Package first, orchestrate later.** A good image is useful on every platform.
- **Keep every manifest in Git** and use `apply`. A command typed into a terminal leaves no plan on the
  door.
- **Do not keep anything important inside a container.** Assume that it can vanish at any moment.
- **Run two copies of whatever people depend on.** One copy is an outage waiting for a reason.
- **Give each version its own tag.** If `v1` can mean two different things, no plan is reliable.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `no matches for kind "Deploymnet" in version "apps/v1"` | A typing mistake in `kind`, or the wrong `apiVersion` | Correct the spelling; `kubectl api-resources` lists the kinds |
| `strict decoding error: unknown field "spec.replica"` | A misspelt field, or one indented under the wrong parent | `kubectl explain deployment.spec` lists the fields |
| `No resources found in default namespace` | You are looking in the wrong namespace | Add `--namespace lesson-01`, or set it as shown above |
| You delete a Pod and it comes back | A Deployment is doing its job | Delete the Deployment, not the Pod |
| `The connection to the server ... was refused` | The cluster is not running | `bash cluster/up.sh` |
| `AlreadyExists` | You used `create` twice | Use `apply` |

## Break it, then fix it

Someone wants three copies and wrote [manifests/broken.yaml](manifests/broken.yaml) in a hurry. Apply it:

```bash
kubectl apply -f lessons/01-why-kubernetes/manifests/broken.yaml
```

It is refused. Fix the file until it is accepted and `kubectl get pods` shows three Pods. There are two
mistakes, and Kubernetes will name both of them, one after the other. Read each message slowly before you
change anything: learning to trust error messages is the real exercise.

<details>
<summary>Hint</summary>

The first message puts a word in quotation marks. Compare it, letter by letter, with the same line in
`booking.yaml`. After you fix it, the second message names a field and the path to it: `spec.replica`
means the line `replica:` directly under `spec:`.

</details>

<details>
<summary>Solution</summary>

The first message is about the kind:

```text
error: resource mapping not found for name: "booking" namespace: "" from "broken.yaml":
no matches for kind "Deploymnet" in version "apps/v1"
ensure CRDs are installed first
```

Change `Deploymnet` to `Deployment`. The last line of the message is a red herring here: CRDs are a way
to add new kinds (lesson 22), and yours only had a spelling mistake. Apply again:

```text
The request is invalid: patch: Invalid value: "map[metadata: ... spec:map[replica:3 replicas:<nil>]]":
strict decoding error: unknown field "spec.replica"
```

The middle of this message is a long copy of your file, which you can skip. The useful part is at the end.
(If you had deleted `booking` first, the message starts differently and ends the same.)

Change `replica` to `replicas`, apply, and count:

```text
NAME                      READY   STATUS    RESTARTS   AGE
booking-cf4467bc5-g6t9l   1/1     Running   0          5s
booking-cf4467bc5-jxnd5   1/1     Running   0          3s
booking-cf4467bc5-nmtx4   1/1     Running   0          17s
```

Notice that nothing restarted. Kubernetes had two copies, the
plan now said three, so it added one.

</details>

## The story so far

The ferry company's booking service is packed in an image, runs as two copies on two machines, and comes
back when a copy disappears. You asked for that with a file instead of a list of steps. Still missing: you
do not know yet who does the work behind the scenes, the service cannot be reached without a temporary
tunnel, and it forgets every booking when it restarts. Lesson 02 opens the cluster and looks at who does
what.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Containers instead of installing on machines | The same program everywhere | An image to build and keep up to date |
| Containers instead of virtual machines | Quick starts, little memory | A shared kernel, so weaker isolation |
| Desired state instead of scripts | Repeatable, self-correcting, reviewable | Things change without you typing anything, which takes getting used to |
| Kubernetes instead of one machine | Survives lost machines, one way to run everything | Idle cost, upgrades, and a lot to learn |
| Managed instead of your own cluster | Someone else runs the control plane | A provider's limits and prices |

## Check yourself

**1. What is the difference between an image and a container?**

<details>
<summary>Answer</summary>

An image is a read-only package: the program and its files. A container is a running copy of it. One
image can be started as many containers, and nothing a container does changes the image.

</details>

**2. You delete a Pod that belongs to a Deployment, and a new one appears. Who asked for it?**

<details>
<summary>Answer</summary>

You did, when you applied the file. The Deployment still says two copies. Kubernetes found one, compared
it with the plan and corrected the difference. To really stop the app, change the plan: delete the
Deployment or set its count to zero.

</details>

**3. A machine with one of your Pods loses power. What do users notice, and when is the Pod replaced?**

<details>
<summary>Answer</summary>

Some requests fail until the machine is marked `NotReady`, which took about 50 seconds in our test. After
that the copies on other machines take all the traffic. The replacement Pod came only after almost six
minutes, because Kubernetes gives a silent machine five minutes to come back.

</details>

**4. A friend has one website with a few hundred visitors a day and asks whether to use Kubernetes. What do you say?**

<details>
<summary>Answer</summary>

Probably not. One machine with Docker, or an application platform, does the job with far less to run and
learn. Package the site as an image anyway. It keeps the door open, because every platform in this lesson
that runs containers can run it.

</details>

**5. A blog post recommends a feature that is alpha in 1.38. Can you use it at work?**

<details>
<summary>Answer</summary>

Not in production. Alpha features are off by default, may have bugs, and may change or disappear without
notice in the next release. Try it on a cluster you can delete, and look again when it is beta or stable.

</details>

## Key points

- An image packs a program with everything it needs. A container is a running copy.
- Containers make a program portable. They do not keep it running across machines.
- With Kubernetes you describe the result, and it keeps comparing that with reality.
- Self-healing takes time. Run more than one copy.
- A cluster has a real cost. For one small app, simpler tools are often better.
- Build on stable features, be careful with beta, and only play with alpha.

## Clean up

```bash
docker rm --force one two
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-01
```

Keep the cluster for the next lesson. To remove it completely: `bash cluster/down.sh`

To check everything in this lesson automatically: `bash lessons/01-why-kubernetes/verify.sh`

## Read more

- [Kubernetes overview](https://kubernetes.io/docs/concepts/overview/)
- [Images](https://kubernetes.io/docs/concepts/containers/images/)
- [kubectl quick reference](https://kubernetes.io/docs/reference/kubectl/quick-reference/)
- [Supported releases](https://kubernetes.io/releases/) and [what alpha, beta and stable mean for APIs](https://kubernetes.io/docs/reference/using-api/#api-versioning)
