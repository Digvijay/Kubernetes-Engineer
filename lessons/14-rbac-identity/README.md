# 14. Identity and permissions: who may do what

[Previous: Autoscaling](../13-autoscaling/README.md) | [Course home](../../README.md) | [Next: Pod security and supply chain](../15-pod-security-supply-chain/README.md)

**Time:** 75 to 90 minutes | **Runs on:** the course cluster | **You need:** lessons 03 and 06

**After this lesson you can** tell a 401 from a 403, give a person, an app and a pipeline exactly the
access they need, check any permission in one command, explain how a harmless-looking permission becomes
control of a whole cluster, and close that path.

## In plain words

At a large swimming pool, the front desk checks who you are and fastens a wristband to your arm. After
that, nobody asks for your name. The door to the sauna looks at the colour of the band. A yellow band opens
the changing rooms and the main pool, a blue one also opens the sauna, and at closing time every band
stops working.

Two questions, asked in two places: *who are you?* at the desk, *may you come in here?* at each door.

Now think about the person who works the desk. Their own band opens only the front office. But they can
print bands. Nothing stops them from printing the one that opens the pump room and putting it on. So the
most powerful person in the building is not the one with the most doors on their band. It is the one who
can hand out bands.

Kubernetes works in the same way, including that last part. This lesson builds the bands and the doors,
then plays the dishonest clerk.

## Words you will meet

| Word | Meaning |
|---|---|
| Authentication | Finding out who sends a request |
| Authorisation | Deciding whether that sender may do this |
| Service account | An identity for a program, stored in the cluster |
| Token | A signed text that proves an identity, sent with each request |
| RBAC | Role-based access control: permissions are written in roles, and roles are given to identities |
| Role, ClusterRole | A list of allowed actions, in one namespace or for the whole cluster |
| RoleBinding, ClusterRoleBinding | Gives a role to people or programs |
| Verb | The action in a rule: get, list, watch, create, update, patch, delete |
| Privilege escalation | Using a permission you have to gain one you were not given |
| Audit log | The API server's record of who did what |

## The problem

Everything in a cluster happens through the API server: `kubectl`, the controllers, the machines
themselves. So far you have used one identity for all of it. Ask who you are:

```bash
kubectl auth whoami
kubectl auth can-i '*' '*'
```

```text
ATTRIBUTE   VALUE
Username    kubernetes-admin
Groups      [kubeadm:cluster-admins system:authenticated]

yes
```

You may do anything to everything. That is convenient on a practice cluster. Give the same file to a build
pipeline, and whoever steals one line from its log owns the cluster. Give it to a colleague, and one
command in the wrong window deletes production.

## How it works

![The path of a request through the API server. A request arrives with a certificate or a token. Authentication asks who is calling; if it cannot tell, the answer is 401. Authorisation asks whether a role allows it; if none does, the answer is 403. Otherwise the request is carried out after the admission checks.](images/two-questions.png)

The numbers are useful when something fails. **401 Unauthorized** means "I do not know you": a bad or
expired credential. **403 Forbidden** means "I know you, and no": a missing permission. Different problem,
different fix.

### There is no User object

Try to list the users of your cluster:

```text
error: the server doesn't have a resource type "users"
```

Kubernetes does not store people. It trusts something outside to vouch for them: a company login, a
cloud, or a certificate signed by the cluster's own authority. The last one needs no extra software, so let
us make a colleague called Ana:

```bash
kubectl create namespace lesson-14
kubectl config set-context --current --namespace lesson-14
mkdir -p ~/ana
openssl genrsa -out ~/ana/ana.key 2048
openssl req -new -key ~/ana/ana.key -subj "/CN=ana/O=harbour-staff" -out ~/ana/ana.csr

kubectl apply -f - <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ana
spec:
  request: $(base64 -w0 < ~/ana/ana.csr)
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: 3600
  usages: [client auth]
EOF
kubectl certificate approve ana
sleep 2
kubectl get csr ana -o jsonpath='{.status.certificate}' | base64 -d > ~/ana/ana.crt
```

The name and group come from the certificate itself: `CN` is the user, `O` is the group. Add her to your
`kubectl` configuration as a second context, and look around as Ana:

```bash
cluster=$(kubectl config view --minify -o jsonpath='{.clusters[0].name}')
kubectl config set-credentials ana --client-certificate ~/ana/ana.crt --client-key ~/ana/ana.key
kubectl config set-context ana --cluster "$cluster" --user ana --namespace lesson-14
kubectl --context ana auth whoami
kubectl --context ana get pods || true
```

```text
Username    ana
Groups      [harbour-staff system:authenticated]

Error from server (Forbidden): pods is forbidden: User "ana" cannot list resource "pods" in API group ""
in the namespace "lesson-14"
```

Known, and allowed nothing. That is the starting point for everybody. Read the message slowly: it names the
user, the verb, the resource, the API group and the namespace. Those are the exact fields of the rule she
is missing.

Certificates are fine for a lesson and poor for a company. They cannot be withdrawn before they expire, and
nobody notices when Ana leaves. Connect a real login system instead (your cloud does it for you), and give
roles to **groups**, so that joining and leaving a team is handled in one place.

### Programs get service accounts

Programs are different. Their identity is an object in the cluster, and every namespace starts with one
called `default`. A Pod that names no other runs as that one. Now meet two workloads from
[manifests/apps.yaml](manifests/apps.yaml): `timetable` reads its opening hours from a ConfigMap through
the API, and `booking` never talks to the API at all.

```yaml
kind: Role
metadata:
  name: read-timetable
rules:
  - apiGroups: [""]              # "" is the core group: Pods, Services, ConfigMaps, Secrets
    resources: ["configmaps"]
    resourceNames: ["timetable"] # this one ConfigMap, not every ConfigMap
    verbs: ["get", "watch"]
---
kind: RoleBinding
metadata:
  name: timetable-reads-timetable
subjects:
  - kind: ServiceAccount
    name: timetable
roleRef:
  apiGroup: rbac.authorization.k8s.io
  kind: Role
  name: read-timetable
```

A role is a list of permissions that belongs to nobody. A binding gives it to somebody. Keeping them apart
means the same role can serve many people.

```bash
kubectl apply -f lessons/14-rbac-identity/manifests/apps.yaml
kubectl create secret generic payment-key --from-literal=key=not-a-real-key
kubectl wait --for=condition=Ready pod/timetable --timeout=90s
kubectl exec timetable -- kubectl get configmap timetable
kubectl exec timetable -- kubectl get secret payment-key || true
```

```text
NAME        DATA   AGE
timetable   2      49s

Error from server (Forbidden): secrets "payment-key" is forbidden: User
"system:serviceaccount:lesson-14:timetable" cannot get resource "secrets" ...
```

The app reads what it needs and nothing else. Its full name, `system:serviceaccount:lesson-14:timetable`,
contains the namespace, so accounts with the same name in two namespaces are different identities.

### Rules only add

RBAC has no "deny". A request is allowed if **any** role allows it. You cannot take something away with
another role; you can only avoid giving it. Four combinations cover nearly everything:

| Role | Given with | Result |
|---|---|---|
| Role | RoleBinding | These rights in this namespace |
| ClusterRole | RoleBinding | The same reusable rights, in this namespace only |
| ClusterRole | ClusterRoleBinding | These rights in **every** namespace, present and future |
| Role | ClusterRoleBinding | Not possible |

The second row is underused. Kubernetes ships ClusterRoles called `view`, `edit` and `admin`, made to be
bound inside one namespace. We gave Ana `view` in `lesson-14`: she could list Pods there, could not list
Pods in `kube-system`, and could not read Secrets, because `view` leaves them out on purpose.

### Ask before you guess

```bash
kubectl auth can-i list pods --as ana || true
kubectl auth can-i get configmaps/timetable --as system:serviceaccount:lesson-14:timetable
kubectl auth can-i get configmaps --as system:serviceaccount:lesson-14:timetable || true
kubectl auth can-i --list --as system:serviceaccount:lesson-14:timetable
```

`--as` lets an administrator ask on behalf of somebody else. The second question gets `yes` and the third
`no`, because the rule names one ConfigMap. The command also exits with an error code on `no`, which makes
it easy to test permissions in a script.

### Roles that collect other roles

`view`, `edit` and `admin` are **aggregated**: their rules are collected from every ClusterRole with a
certain label. An add-on can teach `view` about its own objects without editing it. You can build your own,
as [manifests/support.yaml](manifests/support.yaml) does:

```yaml
kind: ClusterRole
metadata:
  name: lesson-14-support
aggregationRule:
  clusterRoleSelectors:
    - matchLabels:
        ferry.example/support: "true"
rules: []                        # the control plane writes this
```

```bash
kubectl apply -f lessons/14-rbac-identity/manifests/support.yaml
sleep 1
kubectl get clusterrole lesson-14-support -o jsonpath='{.rules[*].resources[*]}{"\n"}'
```

```text
pods pods/log deployments replicasets
```

We wrote no rules in that role. They came from two others with the label. The convenience has a price:
whoever can create a ClusterRole with that label can extend everybody who holds the collected role.

## Tokens that expire

A service account proves itself with a token. Make one and look inside. The middle part is only encoded,
not encrypted, so never paste a real token into a website to "decode" it:

```bash
kubectl create token timetable --bound-object-kind Pod --bound-object-name timetable --duration 1h \
  | cut -d. -f2 | tr '_-' '/+' | base64 -d 2>/dev/null; echo
```

```text
"aud": ["https://kubernetes.default.svc.cluster.local"],
"exp": 1798548451,
"iat": 1798544851,
"kubernetes.io": {
    "namespace": "lesson-14",
    "node": { "name": "ferry-worker", ... },
    "pod":  { "name": "timetable", ... },
    "serviceaccount": { "name": "timetable", ... } },
"sub": "system:serviceaccount:lesson-14:timetable"
```

Three things limit the damage if it leaks:

- **Time.** `exp` is one hour after `iat`. Ten minutes is the shortest the API server accepts.
- **Binding.** This token belongs to one Pod. We deleted the Pod and kept using the token. It worked for
  another eight seconds, then every request got a 401. The answer is remembered briefly, which explains the
  delay.
- **Audience.** `aud` says who should accept it. We asked for a token with `--audience payments.ferry.example`
  and sent it to the API server: 401, although it was valid and signed.

You rarely create tokens by hand. When a Pod starts, Kubernetes mounts a token of this kind at
`/var/run/secrets/kubernetes.io/serviceaccount` and renews it before it runs out. This is called a
**projected** token. Old guides describe tokens stored in Secrets that never expire; avoid those.

### Most apps need no token at all

`booking` never calls the API, so a token in its Pod helps only an intruder. One line removes it:

```yaml
kind: ServiceAccount
metadata:
  name: booking
automountServiceAccountToken: false
```

```bash
kubectl get pod timetable -o jsonpath='{.spec.volumes[*].name}{"\n"}'
kubectl get pod -l app=booking -o jsonpath='{.items[0].spec.volumes[*].name}{"\n"}'
```

The first prints a name such as `kube-api-access-vxhwn`, the second an empty line.

## A pipeline that could not read Secrets, and read all of them

Now the clerk who prints wristbands. The pipeline account in [manifests/ci.yaml](manifests/ci.yaml) looks
careful. It works in one namespace, has no wildcard, and does not mention Secrets:

```yaml
rules:
  - apiGroups: ["apps"]
    resources: ["deployments"]
    verbs: ["get", "list", "watch", "create", "update", "patch"]
  - apiGroups: [""]
    resources: ["pods"]
    verbs: ["get", "list", "watch", "create"]
  - apiGroups: [""]
    resources: ["pods/log"]
    verbs: ["get"]
```

Become the pipeline, using nothing but its token:

```bash
kubectl apply -f lessons/14-rbac-identity/manifests/ci.yaml
kubectl config set-credentials ci --token "$(kubectl create token ci --duration=1h)"
kubectl config set-context ci --cluster "$cluster" --user ci --namespace lesson-14
kubectl --context ci get secrets || true
```

```text
Error from server (Forbidden): secrets is forbidden: User "system:serviceaccount:lesson-14:ci" cannot
list resource "secrets" in API group "" in the namespace "lesson-14"
```

As promised. Now let the pipeline do the one thing it is allowed to do, create a Pod.
[manifests/peek.yaml](manifests/peek.yaml) puts the Secret into an environment variable and prints it:

```bash
kubectl --context ci create -f lessons/14-rbac-identity/manifests/peek.yaml
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/peek --timeout=90s
kubectl --context ci logs peek
```

```text
not-a-real-key
```

The API server never checked whether the creator of a Pod may read the Secrets it mounts. **Creating Pods
in a namespace includes reading its Secrets.** Creating Deployments, Jobs or anything else that makes Pods
counts too.

It gets worse. Somebody installed a clean-up tool in the same namespace and gave it `cluster-admin`,
"because it did not work otherwise":

```bash
kubectl apply -f lessons/14-rbac-identity/manifests/cleaner-risky.yaml
kubectl --context ci create -f lessons/14-rbac-identity/manifests/escalate-pod.yaml
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/borrowed-badge --timeout=90s
kubectl --context ci logs borrowed-badge
```

The Pod contains one interesting line, `serviceAccountName: cleaner`. Its output, shortened:

```text
NAMESPACE     NAME                     TYPE                            DATA   AGE
kube-system   bootstrap-token-abcdef   bootstrap.kubernetes.io/token   6      20m
lesson-14     payment-key              Opaque                          1      58s
```

![How a pipeline account gains cluster-wide access. The ci token may create Pods. It creates one that names the service account cleaner. In the same namespace the Pod gets the token of cleaner and lists every Secret in the cluster. After the fix, with cleaner in another namespace, the request is refused.](images/borrowed-account.png)

From "may create Pods in one namespace" to every Secret in the cluster, with two files and no software
flaw. Each step was allowed by a rule that somebody wrote.

### Close the path

No rule for `ci` alone can fix this. A pipeline that cannot create Pods cannot deploy. The repair is on the
other side, in [manifests/cleaner-safe.yaml](manifests/cleaner-safe.yaml), and it has two parts:

1. **Move the powerful account away.** A Pod can only use accounts from its own namespace, so `cleaner` now
   lives in `lesson-14-tools`, where `ci` may create nothing.
2. **Shrink it.** A tool that deletes finished Jobs needs `get`, `list` and `delete` on Jobs. That is its
   whole role now.

```bash
kubectl delete pod borrowed-badge peek
kubectl delete -f lessons/14-rbac-identity/manifests/cleaner-risky.yaml
kubectl apply -f lessons/14-rbac-identity/manifests/cleaner-safe.yaml
kubectl --context ci create -f lessons/14-rbac-identity/manifests/escalate-pod.yaml || true
```

```text
Error from server (Forbidden): ... pods "borrowed-badge" is forbidden: error looking up service account
lesson-14/cleaner: serviceaccount "cleaner" not found
```

`ci` can still read `payment-key` through a Pod. That is not a leftover mistake. **A namespace is the real
border.** Whoever may run workloads in it should be trusted with everything in it. When that is not true,
make two namespaces.

## The permissions that hand out permissions

| Permission | Why it is more than it seems |
|---|---|
| `create` Pods, Deployments, Jobs | Use any Secret and any service account in the namespace |
| `get`, `list` or `watch` Secrets | Read passwords and keys. `list` alone is enough |
| `patch` on `pods/ephemeralcontainers` | Add a debug container (lesson 03) to a running Pod and read its Secrets and token. `edit` and `admin` leave it out |
| `create` on `pods/exec` | Run commands inside a Pod, with everything it can reach |
| `bind` on roles | Give yourself a role with more rights than you have |
| `escalate` on roles | Write rules into a role that you do not hold yourself |
| `impersonate` | Act as another user, or as a group |
| `create` on `serviceaccounts/token` | Issue yourself a token for an account |
| `get` on `nodes/proxy` | Reach the kubelet, which can run commands in Pods, past the audit log |
| `patch` Namespaces | Change labels that security rules rely on (lessons 15 and 16) |
| `*` as a verb or resource | Everything above, and whatever is added later |

We tested the ephemeral container first: a user who could not read Secrets or use `kubectl exec` added a debug
container to a running Pod, and it printed the Secret from the environment of the app next to it. Three more we
tested as Ana.

**The built-in brake.** Given only `create` on roles and bindings, she tried to give herself more:

```text
rolebindings.rbac.authorization.k8s.io "grab" is forbidden: user "ana" ... is attempting to grant RBAC
permissions not currently held:
{APIGroups:["*"], Resources:["*"], Verbs:["*"]}
```

Kubernetes refuses to let you hand out rights you do not have. The verbs `bind` and `escalate` exist to
switch that brake off. We added `bind` and nothing else, she bound `cluster-admin` to herself in the
namespace, and `can-i '*' '*'` answered `yes`.

**Listing is reading.** With `list` on Secrets but not `get`:

```text
$ kubectl get secret payment-key
Error from server (Forbidden): secrets "payment-key" is forbidden: User "ana" cannot get resource "secrets" ...

$ kubectl get secrets -o jsonpath='{.items[?(@.metadata.name=="payment-key")].data.key}' | base64 -d
not-a-real-key
```

The answer to a list request contains the complete objects. `kubectl` shows a tidy table and hides it.

## Who did what: the audit log

Would anybody have noticed? Only with an **audit log**, in which the API server records requests. It is off
unless somebody configures it, and it is off in the course cluster. Managed clusters usually offer it as a
setting.

A policy file such as [manifests/audit-policy.yaml](manifests/audit-policy.yaml) decides what is written,
for each kind of request: `None`, `Metadata` (who, what, when), `Request` (plus what was sent) or
`RequestResponse`. Never log the contents of Secrets. We switched it on in a test cluster with the API
server flags `--audit-policy-file` and `--audit-log-path`, repeated the attack, and found this (shortened):

```text
system:serviceaccount:lesson-14:ci       create  pods     borrowed-badge   201
    RBAC: allowed by RoleBinding "ci-releases/lesson-14" of Role "release"
system:serviceaccount:lesson-14:cleaner  list    secrets                   200
    RBAC: allowed by ClusterRoleBinding "lesson-14-cleaner" of ClusterRole "cluster-admin"
```

Every entry names the binding that allowed it. So the log shows what happened and also which rule to fix.

## Identity outside the cluster

Pods often need something from their cloud: a storage account, a database. The old way was a cloud password
in a Secret, valid for years. The better way is **workload identity**, and you already know the parts:

1. The Pod gets a projected token with an audience meant for the cloud.
2. The cloud has been told to trust this cluster's signing key, which the API server publishes.
3. The cloud checks signature, audience and account name, then returns its own short-lived credential.

No password is stored anywhere. The names differ: Microsoft Entra Workload ID on AKS, IAM roles for service
accounts or Pod Identity on EKS, Workload Identity Federation on GKE. Lesson 24 uses the first. The same
exchange lets a pipeline outside the cluster work without a stored key.

It also makes this lesson matter more. Whoever can create a Pod with that service account now also has its
access in the cloud.

## Design guidance

- **One service account for each app**, and `automountServiceAccountToken: false` unless it calls the API.
- **Start from nothing** and add what the error message names. Do not start wide and hope to tighten it.
- **Prefer RoleBinding.** Every ClusterRoleBinding needs a reason that you could explain to a colleague.
- **Bind groups, not people.**
- **Keep powerful tools in namespaces of their own**, where only administrators may create Pods.
- **Keep `cluster-admin` for emergencies.** Work with a smaller role, and let trusted people impersonate a
  larger one on purpose.
- **Test permissions like code.** `kubectl auth can-i` in a pipeline catches the wildcard someone adds later.

**When RBAC is not enough.** It answers "may you create a Pod?", never "may you create a Pod like *this*?".
Rules about the contents of an object are the job of admission: lesson 15 introduces it, and lesson 22 goes
deeper.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| `Forbidden`, though the role lists the resource | Wrong `apiGroups`: Deployments are in `apps`, not `""` | Copy the group from the error message |
| `Forbidden` on `kubectl logs` | `pods/log` is a separate resource | Add it to the role |
| `Unauthorized` after an hour | A hand-made token ran out | Create a new one, or let Kubernetes renew it |
| A role exists, and nothing changes | No binding, or the subject names the wrong namespace | `kubectl describe rolebinding` |
| `kubectl --token` still acts as administrator | Your configuration also sends a client certificate, and that won | Use a separate context, as above |
| `can-i create pods/exec` says yes, the request is refused | It asked about a Pod *named* `exec` | Use `can-i create pods --subresource=exec` |
| `cannot change roleRef` | A binding's role is fixed | Delete the binding and create it again |

The fifth one caught us. We passed the token of a powerless account with `--token`, and `whoami` answered
`kubernetes-admin`. A permission test done that way always passes.

## Break it, then fix it

A reporting tool should list Deployments:

```bash
kubectl apply -f lessons/14-rbac-identity/manifests/broken.yaml
kubectl get deployments --as system:serviceaccount:lesson-14:reporter || true
```

It is refused, although the role plainly says `deployments` and the binding is correct. Find the cause from
the error message alone.

<details>
<summary>Hint</summary>

Compare each part of the message with the rule: verb, resource, API group, namespace.

</details>

<details>
<summary>Solution</summary>

The message ends with `in API group "apps"`. The rule says `apiGroups: [""]`, the core group, and there are
no Deployments in it. Kubernetes accepted the rule without a warning, because a rule may name things that do
not exist yet. Change it to `["apps"]`:

```bash
sed 's/apiGroups: \[""\]/apiGroups: ["apps"]/' lessons/14-rbac-identity/manifests/broken.yaml | kubectl apply -f -
kubectl get deployments --as system:serviceaccount:lesson-14:reporter
```

`kubectl api-resources` lists the group of every resource.

</details>

## The story so far

People, apps and pipelines of the ferry company now have their own identities and only the access they
need. The Pods themselves are still trusted blindly: nothing checks which image they run or whether they
run as root. That is lesson 15.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Narrow roles | A stolen credential does little | More roles to write and maintain |
| Built-in `view` and `edit` | Nothing to write | `edit` includes Secrets and creating Pods |
| `resourceNames` | Access to a single object | Cannot limit `create`; must list new names |
| Short-lived tokens | Leaks expire | Clients must fetch new ones |
| More namespaces | Borders that hold | More objects, and more to organise |
| Audit log | You can answer "who did this?" | Storage, and care with sensitive data |

## Check yourself

**1. A pipeline gets a 401 today and got a 403 yesterday. What changed?**

<details>
<summary>Answer</summary>

Yesterday it was recognised and lacked a permission. Today it is not recognised at all: its token has
probably expired or been revoked. Adding roles will not help.

</details>

**2. Why can an account without any access to Secrets still read them?**

<details>
<summary>Answer</summary>

Because it can create Pods. A Pod may use any Secret in its namespace, and the API server does not compare
that with the rights of whoever created it.

</details>

**3. You want a user to have the built-in `edit` role except for deleting Services. Can you add a rule that forbids it?**

<details>
<summary>Answer</summary>

No. RBAC rules only add. Write a role with exactly the rights you want, or block the action with an
admission policy.

</details>

**4. What does the `bind` verb allow, and why does it exist?**

<details>
<summary>Answer</summary>

It lets someone give out a role with more rights than they hold. Normally Kubernetes refuses that. It exists
for tools that manage permissions for others, and it is close to being an administrator. You can limit it to
certain roles with `resourceNames`.

</details>

**5. A Pod was deleted, but somebody copied its token first. How long is it dangerous?**

<details>
<summary>Answer</summary>

In our test, eight seconds. The token is bound to the Pod, so the API server refuses it once the Pod is gone,
after a short memory of earlier answers.

</details>

**6. Your app does not use the Kubernetes API. What should you change?**

<details>
<summary>Answer</summary>

Give it its own service account with `automountServiceAccountToken: false`. Otherwise every copy carries a
credential that it does not need.

</details>

## Key points

- 401 means unknown, 403 means known and not allowed.
- Rules only add. Start from nothing.
- Creating Pods includes using every Secret and every service account in that namespace.
- A namespace is the border that holds. Keep powerful accounts on the other side of it.
- `list` on Secrets reads them. `bind`, `escalate` and `impersonate` are administrator rights in disguise.
- Tokens should be short, bound to a Pod and meant for one audience.

## Clean up

```bash
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-14 lesson-14-tools
kubectl delete clusterrole lesson-14-support lesson-14-support-logs lesson-14-support-rollouts
kubectl delete csr ana
kubectl config delete-context ana
kubectl config delete-context ci
kubectl config delete-user ana
kubectl config delete-user ci
rm -r ~/ana
```

To check everything in this lesson automatically: `bash lessons/14-rbac-identity/verify.sh`

## Read more

- [Using RBAC authorization](https://kubernetes.io/docs/reference/access-authn-authz/rbac/) and [RBAC good practices](https://kubernetes.io/docs/concepts/security/rbac-good-practices/)
- [Service accounts](https://kubernetes.io/docs/concepts/security/service-accounts/)
- [Auditing](https://kubernetes.io/docs/tasks/debug/debug-cluster/audit/)
