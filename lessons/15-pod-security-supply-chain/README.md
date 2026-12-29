# 15. Pod security and the supply chain: trust less, check more

[Previous: Identity and permissions](../14-rbac-identity/README.md) | [Course home](../../README.md) | [Next: Network policy](../16-network-policy/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04 and 14

**After this lesson you can** see what a container is really allowed to do, take away what it does not
need, make a namespace refuse careless Pods, find known holes in an image, check where an image came from,
and limit which registries your cluster trusts.

## In plain words

A museum borrows a precious clock for an exhibition. Two very different kinds of care begin.

First, **is it the right clock, and is it sound?** The crate arrives with a seal, a list of its parts and
papers that say who packed it. A specialist looks for woodworm. If the seal is broken or the papers are
missing, the crate does not leave the loading bay.

Second, **what if we were wrong anyway?** The clock stands in a locked glass case. The case is fixed to the
floor, has no door into the next room, and nobody left the curator's keys inside. If there is woodworm after
all, it stays in that case.

A careful museum does both. Checking the papers does not help once something slips through, and a glass case
does not turn a forgery into an original.

For programs, the first part is called the **supply chain**: everything that happens to your software before
it runs. The second is **Pod security**: what it may do once it does.

## Words you will meet

| Word | Meaning |
|---|---|
| securityContext | The part of a Pod that says which privileges it has |
| root | User number 0, the administrator of a Linux system |
| Capability | One slice of root's power, for example changing file owners or network settings |
| System call | A request from a program to the Linux kernel |
| seccomp | A filter for system calls |
| User namespace | A private numbering of users: root inside, an ordinary user outside |
| Pod Security Admission | The built-in check that refuses Pods below a chosen level |
| Digest | A fingerprint of an image's exact contents |
| CVE | A public, numbered report of a security hole |
| SBOM | Software bill of materials: the list of parts inside an image |
| Provenance | A signed statement of where and from which source something was built |

## The problem

Containers share the kernel of their machine. A container is a process with a restricted view, not a small
computer of its own. So what a process may do **inside** matters for everything **outside**. Let us look
into a container that was started with no security settings at all:

```bash
kubectl create namespace lesson-15
kubectl config set-context --current --namespace lesson-15
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/root.yaml
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/locked.yaml
kubectl wait --for=condition=Ready pod/root pod/locked --timeout=90s
kubectl exec root -- sh -c 'id; grep -E "^(CapEff|NoNewPrivs|Seccomp):" /proc/self/status; touch /bin/tool && echo changed /bin'
```

```text
uid=0(root) gid=0(root) groups=0(root),10(wheel)
CapEff:	00000000a80425fb
NoNewPrivs:	0
Seccomp:	0
changed /bin
```

In words: it is root. It holds 14 capabilities (the bits in that number). It may gain more privileges. It
has **no** system call filter. And it can overwrite its own programs, which is the first thing an intruder
wants. Nobody asked for any of this. It is what you get when you say nothing.

Seen from the machine, that process is also user 0. If a flaw in the kernel lets it out of the container, it
steps out as the administrator.

## How it works

![The way of an image into a locked Pod. Before the cluster: build a small image, scan it, sign it and refer to it by digest. At the cluster, admission compares the Pod with the security level and the trusted registries. It is either refused, or it runs with no root user, no capabilities, a read-only filesystem and filtered system calls.](images/from-build-to-pod.png)

We start on the right, with the glass case, because it helps even when everything else fails.

### Take privileges away

[manifests/locked.yaml](manifests/locked.yaml) runs the same image with a few more lines:

```yaml
spec:
  securityContext:                     # for the whole Pod
    runAsNonRoot: true
    runAsUser: 10001
    runAsGroup: 10001
    seccompProfile:
      type: RuntimeDefault
  containers:
    - name: shell
      securityContext:                 # for one container
        allowPrivilegeEscalation: false
        readOnlyRootFilesystem: true
        capabilities:
          drop: ["ALL"]
```

```bash
kubectl exec locked -- sh -c 'id; grep -E "^(CapEff|NoNewPrivs|Seccomp):" /proc/self/status; touch /bin/tool || true'
```

```text
uid=10001 gid=10001 groups=10001
CapEff:	0000000000000000
NoNewPrivs:	1
Seccomp:	2
touch: /bin/tool: Read-only file system
```

| Setting | What it takes away | What usually breaks |
|---|---|---|
| `runAsNonRoot`, `runAsUser` | Root inside the container | Images that expect to be root, volumes with other owners |
| `capabilities: drop: ["ALL"]` | Root's special powers, one by one | Tools that change file owners or the network |
| `allowPrivilegeEscalation: false` | Gaining rights through programs such as `sudo` | Almost nothing |
| `readOnlyRootFilesystem` | Changing the image's files | Apps that write logs, caches or temporary files |
| `seccompProfile: RuntimeDefault` | Rare and risky system calls | Almost nothing |

Two details people miss. `runAsUser` does not set the **group**: without `runAsGroup`, our Pod ran as user
10001 with group 0, the group of root. And `runAsNonRoot` changes nothing by itself. It is a check that
refuses to start a container that would be root:

```text
NAME      READY   STATUS                       RESTARTS
nonroot   0/1     CreateContainerConfigError   0

container has runAsNonRoot and image will run as root
```

### User namespaces: root that is not root

Some software insists on being root. Since Kubernetes 1.36, **user namespaces** are stable, and one line
turns them on for a Pod: `hostUsers: false`. The numbers inside the container are then translated to
unused, unprivileged numbers on the machine. We started `root.yaml` a second time with that line:

```text
                       inside the container    on the machine
without hostUsers      user 0                  user 0
hostUsers: false       user 0                  user 287113216
```

Inside, it believes it is root. Outside, it is nobody. The documentation asks for Linux 6.3 or newer and a
recent container runtime; the course cluster has both. It is a choice per Pod, not the default, and it is a
good line to add even when you also run as a normal user.

### The booking service, hardened

[manifests/hardened.yaml](manifests/hardened.yaml) puts it all together for our app. Beyond the lines above,
it has three that deserve a comment:

```yaml
    spec:
      automountServiceAccountToken: false  # it never calls the Kubernetes API (lesson 14)
      hostUsers: false                     # root inside the Pod is nobody on the node
      ...
          volumeMounts:
            - name: data
              mountPath: /data
      volumes:
        - name: data                       # the only place the app can write
          emptyDir:
            sizeLimit: 64Mi
```

A read-only filesystem does not mean an app cannot write. It means you say **where**. Bookings must survive a
Pod, so a real installation would use a persistent volume here (lesson 09).

## Make the namespace insist

One good file does not protect a cluster. The next one may be careless. **Pod Security Admission** is built
into the API server (stable since 1.25) and works with labels on a namespace. It knows three levels:

| Level | Idea | Refuses, for example |
|---|---|---|
| `privileged` | No limits; for system software | Nothing |
| `baseline` | Stops the known ways out of a container | Privileged containers, host network, host folders |
| `restricted` | Current good practice | Also root, extra capabilities, a missing seccomp profile |

and three modes, which can use different levels at the same time:

| Mode | When a Pod breaks the level |
|---|---|
| `enforce` | Refuse it |
| `warn` | Let it run, and tell the person who applied it |
| `audit` | Let it run, and note it in the audit log |

`restricted` is not everything in this lesson. It does **not** ask for `readOnlyRootFilesystem`, for example: we
left that line out of `locked.yaml`, and a restricted namespace still accepted it. Set it yourself.

Try the strictest one:

```bash
kubectl create namespace lesson-15-strict
kubectl label namespace lesson-15-strict pod-security.kubernetes.io/enforce=restricted
kubectl -n lesson-15-strict apply -f lessons/15-pod-security-supply-chain/manifests/root.yaml || true
```

```text
Error from server (Forbidden): pods "root" is forbidden: violates PodSecurity "restricted:latest":
allowPrivilegeEscalation != false (container "shell" must set securityContext.allowPrivilegeEscalation=false),
unrestricted capabilities (container "shell" must set securityContext.capabilities.drop=["ALL"]),
runAsNonRoot != true (pod or container "shell" must set securityContext.runAsNonRoot=true),
seccompProfile (pod or container "shell" must set securityContext.seccompProfile.type to "RuntimeDefault" ...)
```

A helpful refusal: it lists every field to add.

### The Deployment that was accepted and never ran

Now the ordinary booking Deployment from [manifests/plain.yaml](manifests/plain.yaml), which says nothing
about security, in the same strict namespace:

```bash
kubectl -n lesson-15-strict apply -f lessons/15-pod-security-supply-chain/manifests/plain.yaml
sleep 4
kubectl -n lesson-15-strict get deployment,replicaset,pod
```

```text
Warning: would violate PodSecurity "restricted:latest": allowPrivilegeEscalation != false ...
deployment.apps/booking created

NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
deployment.apps/booking   0/2     0            0           4s

NAME                                 DESIRED   CURRENT   READY   AGE
replicaset.apps/booking-6dffb6dc78   2         0         0       4s
```

`created`, and no Pods. Enforcement applies to **Pods**, not to the objects that make them. The API server
accepted the Deployment, the ReplicaSet tried to create Pods, and those were refused, again and again. There is
no Pod to describe and no log to read. The person at a terminal sees a warning; a pipeline that checks only for
`created` reports success.

The evidence sits one level up:

```bash
kubectl -n lesson-15-strict get deployment booking \
  -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].reason}{"\n"}'
kubectl -n lesson-15-strict get events --field-selector reason=FailedCreate
```

```text
FailedCreate
... Error creating: pods "booking-6dffb6dc78-fnpsz" is forbidden: violates PodSecurity "restricted:latest" ...
```

This is the same lesson as in lesson 04: ask `kubectl rollout status`, not whether the file was accepted. The
hardened version runs without complaint:

```bash
kubectl -n lesson-15-strict apply -f lessons/15-pod-security-supply-chain/manifests/hardened.yaml
kubectl -n lesson-15-strict rollout status deployment booking --timeout=90s
```

On the machine, its process now runs as user 1705453329, with no capabilities, no way to gain any, and a
system call filter.

### Tighten a namespace that is already in use

Do not switch on `enforce` and hope. Ask first. A dry run checks the Pods that are running now:

```bash
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/plain.yaml
kubectl rollout status deployment booking --timeout=60s
kubectl label --dry-run=server --overwrite namespace lesson-15 pod-security.kubernetes.io/enforce=restricted
```

```text
Warning: existing pods in namespace "lesson-15" violate the new PodSecurity enforce level "restricted:latest"
Warning: booking-6dffb6dc78-5cz58 (and 2 other pods): allowPrivilegeEscalation != false, unrestricted
capabilities, runAsNonRoot != true, seccompProfile
```

Then enforce the level everybody already meets, and warn about the one you want:

```bash
kubectl label namespace lesson-15 \
  pod-security.kubernetes.io/enforce=baseline \
  pod-security.kubernetes.io/warn=restricted \
  pod-security.kubernetes.io/audit=restricted
```

From now on a privileged Pod is refused, a merely careless one runs with a warning, and the audit log collects
the rest. When the warnings stop, raise `enforce`.

Leave `kube-system` alone. In our cluster the network agent, `kube-proxy`, etcd and others all break even
`baseline`, because running the machine is their job.

## Know what you run

Now the left side of the picture.

### Small images

Compare the course app with an old but popular base image, using the scanner **Trivy**:

```bash
trivy() {
  docker run --rm -v ~/scan:/scan:ro -v trivy-cache:/root/.cache \
    ghcr.io/aquasecurity/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36 "$@"
}
mkdir -p ~/scan
docker save ferry/booking:v1 -o ~/scan/booking.tar
trivy image --quiet --scanners vuln --input /scan/booking.tar
trivy image --quiet --scanners vuln --severity HIGH,CRITICAL python:3.9-slim-bullseye | grep Total
```

We hand the scanner a file, and only to read. Many guides mount `/var/run/docker.sock` instead, so that it can
find local images by itself. Whoever can use that socket can start a privileged container, which makes them root
on the machine. A scanner does not need that. The second image it fetches from its registry.

The first run downloads about 150 MB of vulnerability data. On 29 December 2026 we got:

| Image | Known vulnerabilities | High or critical |
|---|---|---|
| `ferry/booking:v1` | 0 | 0 |
| `python:3.9-slim-bullseye` | 679 | 190 |

Your numbers will differ, because the list grows every day while the image stays the same. **An image that was
clean when you built it does not stay clean.** Scan what is running, not only what you build.

The course app wins because there is so little in it. Its Dockerfile ends with `FROM scratch`: an empty image,
plus one program. There is no shell, no package manager, nothing to exploit and nothing for an intruder to use:

```text
$ kubectl exec deploy/booking -- sh
... exec: "sh": executable file not found in $PATH
```

That works for programs that need nothing around them, as Go programs often do. For Python, Java or Node there are
**distroless** images: the language and its libraries, still no shell. The price is that you cannot look around
inside; `kubectl debug` (lesson 18) attaches a second container with tools when you need them.

Of the 679 findings, 572 had no fix available. So a rule like "zero findings" stops all work, and "ignore
them" stops all security. A workable rule: block critical and high findings **that have a fix**
(`--ignore-unfixed`), give the rest a deadline, and change the base image when the list keeps growing.

### Pin by digest

`ferry/booking:v1` is a label that somebody can move to another image tomorrow. A **digest** is computed from the
contents, so it cannot be moved. Ask what a Pod really runs:

```bash
kubectl get pod locked -o jsonpath='{.spec.containers[0].image}{"\n"}{.status.containerStatuses[0].imageID}{"\n"}'
```

```text
registry.k8s.io/e2e-test-images/busybox:1.37.0-1
registry.k8s.io/e2e-test-images/busybox@sha256:0ffbe172f8d245c83f285c6992b452c53d085661e03ddfd3b484332026e6c8bb
```

You can write both, `name:tag@sha256:...`. The digest decides, and the tag is there for people.

This is not a theoretical worry, and the example is the scanner you just used. In March 2026, attackers
published a malicious Trivy version 0.69.4 and
[moved 76 of 77 version tags](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23) of
its GitHub action to code that stole credentials. Pipelines that used one of those **tags** in the hours that
followed ran it. Trivy images named by digest were not affected, which is why the command above carries one.

Pinning was not full protection, though. The action calls a second one, `setup-trivy`, whose tags were moved as
well. According to the advisory, people who had pinned the action to a commit from before 9 April 2025 were still
exposed: their pinned copy was clean, and it could fetch the malicious helper. A fingerprint fixes one thing, not
what that thing downloads when it runs. So pin your tools, look at what they fetch, and give them little to steal.

### Signatures, provenance and the list of parts

A digest says "exactly this image". It does not say who made it. Three documents fill the gap:

- **Signature:** a known identity vouches for this digest.
- **Provenance:** a signed note that says which source and which build system produced it.
- **SBOM:** the list of parts. When the next big hole is announced, you search your lists instead of opening every
  image.

Kubernetes publishes these for its own images, so we can check one. **Cosign** verifies that the `kubectl` image
was built by the Kubernetes release process, and we read the source commit from the statement:

```bash
docker run --rm ghcr.io/sigstore/cosign/cosign:v3.1.7 verify-attestation registry.k8s.io/kubectl:v1.38.0 \
  --type slsaprovenance1 \
  --certificate-identity krel-staging@k8s-releng-prod.iam.gserviceaccount.com \
  --certificate-oidc-issuer https://accounts.google.com 2>/dev/null \
  | python3 -c '
import base64, json, sys
statement = json.loads(base64.b64decode(json.loads(sys.stdin.readline())["payload"]))
print(statement["predicate"]["buildDefinition"]["resolvedDependencies"][0]["digest"]["gitCommit"])'
kubectl version -o json | grep -m1 gitCommit
```

```text
bc998a1c03da86cbfa27d4904077a94ac827033f
    "gitCommit": "bc998a1c03da86cbfa27d4904077a94ac827033f",
```

The signed statement and the program itself name the same commit. Note the two `--certificate` options: a
signature only means something when you say **whose** you expect. With another name, the check failed and listed
the identities it had found.

For your own images, sign in the pipeline, right after the build. `trivy image --format cyclonedx --input ...` writes an SBOM.

### Let the cluster refuse strangers

All of that is voluntary until the cluster insists. A **ValidatingAdmissionPolicy** (stable since 1.30) is a rule
that the API server checks before it stores an object. [manifests/registries.yaml](manifests/registries.yaml)
allows two sources. Its core is one expression:

```yaml
  validations:
    - expression: >-
        variables.images.all(i, i.startsWith('ferry/') || i.startsWith('registry.k8s.io/'))
```

`variables.images` gathers the images of normal, init **and** debug containers. Rules that check only
`containers` leave two doors open. The policy applies to namespaces that carry a label:

```bash
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/registries.yaml
kubectl label namespace lesson-15 ferry.example/trusted-images=true
sleep 5
kubectl run outsider --image=docker.io/library/nginx:1.29 || true
kubectl debug locked --image=docker.io/library/nginx:1.29 --profile=restricted -- true || true
```

```text
The pods "outsider" is invalid: : ValidatingAdmissionPolicy 'lesson-15-registries' ... denied request:
images must come from ferry/ or registry.k8s.io/, got: docker.io/library/nginx:1.29
```

**A short name is not a local name.** The list contains `ferry/` because the course images were loaded into kind by
hand and never had a registry. But a name without a registry means Docker Hub: `ferry/booking` is
`docker.io/ferry/booking`. We asked for `ferry/anything-from-docker-hub:latest`. The policy let it pass, and the
machine went to Docker Hub to look for it. So this rule also trusts whoever owns the name `ferry` there. That is
acceptable on a practice cluster only.

In a real policy, write the full host of your registry **and the slash after it**, such as
`registry.example.com/ferry/`. The slash matters too: without it, `registry.k8s.io` also accepted
`registry.k8s.io.evil.example/x`.

Like Pod Security, this rule looks at Pods, so a Deployment with a foreign image is accepted and stays at zero.
Our expression compares only the beginning of the name. Checking signatures needs more: a policy engine or a
service of your cloud. Lesson 22 covers the language of these rules and the alternatives.

## Design guidance

- **Start every new namespace with `enforce=restricted`.** It is easy on the first day and hard after a year.
- **Fix the image, not only the Pod.** A `USER` line in the Dockerfile makes the safe way the normal way. The course
  app has one, which is why it was never root.
- **Give apps one writable place**, with a size limit.
- **Pin digests and let a tool update them.** A digest nobody updates keeps its old holes for ever.
- **Copy the images you depend on into your own registry.** You decide when they change, and an outage or a pull
  limit elsewhere does not stop you.
- **Do not collect findings without an owner.** A report nobody reads is not security.

**When restricted does not fit.** Storage drivers, network agents and some monitoring tools need the machine. Put
them in their own namespace at `privileged`, and let few people create Pods there (lesson 14). For code you do not
trust at all, such as customers' scripts, a container is not enough of a border: use a sandboxed runtime or separate
machines.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| Deployment `0/2`, no Pods, no logs | Admission refuses the Pods | Read the ReplicaSet's `FailedCreate` events |
| `CreateContainerConfigError` | `runAsNonRoot`, and the image starts as root | Set `runAsUser`, or fix the image |
| `Read-only file system` in the logs | The app writes outside its volumes | Mount an `emptyDir` at that path |
| `Permission denied` on a volume | The files belong to another user | Set `fsGroup` |
| `seccompProfile` in the refusal, everything else set | It is off unless you ask | Add `type: RuntimeDefault` |
| A short name such as `team/app` passes an allow-list | It means `docker.io/team/app` | List full hosts, with a trailing slash |
| The policy passes for Pods, yet a foreign image runs | Init or debug containers are not covered | Check all three lists, and `pods/ephemeralcontainers` |

## Break it, then fix it

A colleague hardened the booking service and is proud of it. The rollout succeeds and every Pod is ready:

```bash
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/broken.yaml
kubectl expose deployment booking --port 80 --target-port 8080
kubectl rollout status deployment booking --timeout=60s
sleep 5
kubectl exec locked -- wget -qO- http://booking/
kubectl exec locked -- wget -qO- --post-data= 'http://booking/bookings?name=Ana' || true
```

The front page works. Saving a booking returns a 500. Find the reason and repair it **without** removing any security
setting.

<details>
<summary>Hint</summary>

The app writes its own explanation: `kubectl logs deployment/booking | tail -2`. Then look at the environment
variables.

</details>

<details>
<summary>Solution</summary>

```text
"msg":"cannot save the booking","error":"open /bookings.jsonl: read-only file system"
```

`DATA_DIR` is `/`, which belongs to the read-only image. The readiness probe never writes, so it did not notice.
Mount a volume and point the app at it, as [manifests/hardened.yaml](manifests/hardened.yaml) does:

```bash
kubectl apply -f lessons/15-pod-security-supply-chain/manifests/hardened.yaml
kubectl rollout status deployment booking --timeout=90s
sleep 5
kubectl exec locked -- wget -qO- --post-data= 'http://booking/bookings?name=Ana'
```

</details>

## The story so far

The booking service runs without privileges, from an image whose contents we know, in a namespace that refuses
anything less. But if an intruder gets in anyway, they can still talk to every other Pod in the cluster. Lesson 16
closes those doors.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| `restricted` everywhere | Careless Pods never start | Work on old images; some tools need exceptions |
| `scratch` or distroless images | Little to attack, few findings | No shell when something goes wrong |
| `hostUsers: false` | Root inside is harmless outside | Needs a recent kernel and runtime |
| Digests instead of tags | You run exactly what you tested | Somebody or something must update them |
| Registry allow-list | One place to check images | Every new source needs a decision |
| Blocking on scan results | Known holes stay out | Releases stop for problems you did not cause |

## Check yourself

**1. A container runs as root "but only inside the container". Why is that still a problem?**

<details>
<summary>Answer</summary>

Without a user namespace, user 0 inside is user 0 on the machine. Isolation is all that stands in between, and a
kernel flaw removes it. With `hostUsers: false`, root inside is an ordinary user outside.

</details>

**2. `kubectl apply` said `created`, and there are no Pods. Where do you look?**

<details>
<summary>Answer</summary>

At the ReplicaSet's events or the Deployment's `ReplicaFailure` condition. Admission checks Pods, not the Deployment
that makes them.

</details>

**3. What is the difference between `runAsNonRoot: true` and `runAsUser: 10001`?**

<details>
<summary>Answer</summary>

`runAsUser` chooses the user. `runAsNonRoot` only checks that it is not root, and refuses to start the container
otherwise. Use both.

</details>

**4. You pinned `tool:v2.1`. Are you safe from a moved tag?**

<details>
<summary>Answer</summary>

No. A version tag can be moved like any other; that is what happened to Trivy in March 2026. Only a digest
fixes the contents, and only of that one image, not of what it downloads later.

</details>

**5. An image is signed, and the signature is valid. Does that make it safe?**

<details>
<summary>Answer</summary>

It proves who published it, if you checked for the right identity. It says nothing about security holes. You still need
scanning, and the restrictions around the running Pod.

</details>

## Key points

- Saying nothing gives a container root, 14 capabilities and no system call filter.
- Restrict the Pod first. It helps against holes nobody knows yet.
- Admission refuses Pods, so a refused Deployment looks accepted and stays empty.
- Use a dry run, then `warn`, then `enforce`.
- Small images have fewer holes. Digests fix the contents, signatures the origin.
- Scanners and build tools are part of your supply chain. Pin them too.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-15 lesson-15-strict
kubectl delete -f lessons/15-pod-security-supply-chain/manifests/registries.yaml
docker volume rm trivy-cache
rm -r ~/scan
```

To check the cluster parts of this lesson automatically: `bash lessons/15-pod-security-supply-chain/verify.sh`

## Read more

- [Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/) and [Pod Security Admission](https://kubernetes.io/docs/concepts/security/pod-security-admission/)
- [User namespaces](https://kubernetes.io/docs/concepts/workloads/pods/user-namespaces/)
- [Verify signed Kubernetes artifacts](https://kubernetes.io/docs/tasks/administer-cluster/verify-signed-artifacts/)
- [Validating admission policy](https://kubernetes.io/docs/reference/access-authn-authz/validating-admission-policy/)
