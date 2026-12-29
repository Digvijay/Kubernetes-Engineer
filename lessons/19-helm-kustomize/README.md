# 19. Helm and Kustomize: one application, many environments

[Previous: Troubleshooting](../18-troubleshooting/README.md) | [Course home](../../README.md) | [Next: GitOps](../20-gitops/README.md)

**Time:** 90 minutes | **Runs on:** the course cluster | **You need:** lessons 04, 05 and 06

**After this lesson you can** describe an application once and adapt it to test and production without
copying files, build a small Kustomize overlay and a small Helm chart, install, upgrade and roll back
with Helm 4, avoid the mistakes that both tools stay silent about, and take a chart from the internet
without taking its surprises.

## In plain words

A printer has an order from a travelling theatre: the same poster for twenty towns. Nobody sets the
whole page twenty times. There are two ways to do it.

The first printer sets one complete poster. For each town he adds a slip of paper to the page, on which
it says: "here, Thursday instead of Friday", "add a line about parking". Everyone can read the original
poster, because it is a real poster.

The second printer builds a page with holes in it, one hole for the town, one for the date, one for the
price. Each town sends a list with the words that go in the holes. This is quick, and it can do more.
But the page itself can no longer be read as a poster, and if a list says "10" where the hole expects
"10.00", the mistake is printed twenty times.

Kustomize is the first printer. Helm is the second, and he also keeps a book of every poster he has
delivered, so that he can go back to last week's. This lesson uses both, and shows what each of them
does when the slip or the list is wrong.

## Words you will meet

| Word | Meaning |
|---|---|
| Base | The complete YAML that all environments share |
| Overlay | A small folder with only the differences of one environment |
| Patch | A piece of YAML that is merged into another object |
| Generator | A Kustomize rule that creates a ConfigMap or Secret from given data |
| Chart | A Helm package: templates, default settings and a description |
| Template | YAML with placeholders that Helm fills in |
| Values | The settings that go into the placeholders |
| Release | One installation of a chart in a cluster, with its own name and history |
| Render | Turn an overlay, or a chart and its values, into plain YAML |

## The problem

The ferry company needs the booking service twice: a test system with one copy and the newest version,
and production with three copies, the proven version and a pause before each Pod stops.

The obvious solution is to copy the folder. On the first day the two copies differ in four lines. After
half a year, somebody has added a readiness probe to one of them, and raised a memory limit in the other
during an incident. Now every comparison shows thirty differences. Which are intended, and which were
forgotten? Nobody can say, and that is the real cost: **a copy does not record why it is different.**

What you want is a place for what is shared, and a separate, short place for what is different.

## How it works: two approaches

![Two lanes with the same four steps. Kustomize: 1, a base with complete YAML; 2, an overlay with only the differences; 3, plain YAML; 4, kubectl applies it. Helm: 1, a chart with templates and defaults; 2, a values file; 3, plain YAML; 4, Helm applies it and records a release that it can return to.](images/two-printers.png)

Both end in the same place, with plain YAML that is sent to the API server. Nothing in the cluster needs
to know which tool made it. This has a very practical consequence: **you can always look at the result
before you apply it.** Make a habit of it.

```bash
cd lessons/19-helm-kustomize/manifests
kubectl kustomize kustomize/overlays/test      # render, do not apply
helm template booking chart                    # render, do not apply
```

## Kustomize: patch finished YAML

Kustomize is built into `kubectl`. The [base](manifests/kustomize/base/) is an ordinary Deployment and
Service plus one file that lists them:

```yaml
resources:
  - deployment.yaml
  - service.yaml
configMapGenerator:
  - name: booking-settings
    literals:
      - GREETING=Welcome aboard
```

The [test overlay](manifests/kustomize/overlays/test/kustomization.yaml) refers to the base and states
what is different:

```yaml
resources:
  - ../../base
images:
  - name: ferry/booking
    newTag: v2
configMapGenerator:
  - name: booking-settings
    behavior: merge
    literals:
      - GREETING=TEST SYSTEM, do not book here
```

This file answers the question that a copied folder cannot: what is special about test? Exactly this,
and nothing else. The [production overlay](manifests/kustomize/overlays/production/kustomization.yaml)
sets three replicas, adds a disruption budget, and merges in a short patch for the pause.

Apply both. They have the same object names, so each gets its own namespace:

```bash
kubectl create namespace lesson-19-test
kubectl create namespace lesson-19-production
kubectl apply -n lesson-19-test -k kustomize/overlays/test
kubectl apply -n lesson-19-production -k kustomize/overlays/production
```

To see what they answer, let the API server fetch the page for you. No extra Pod is needed:

```bash
kubectl rollout status -n lesson-19-test deployment/booking
kubectl rollout status -n lesson-19-production deployment/booking
visit() { kubectl get --raw "/api/v1/namespaces/$1/services/$2:80/proxy/"; }
visit lesson-19-test booking
visit lesson-19-production booking
```

```text
{"app":"booking","greeting":"TEST SYSTEM, do not book here","pod":"booking-6699f8dc77-gfjqz","version":"v2"}
{"app":"booking","greeting":"Welcome aboard","pod":"booking-6c98bc9cc4-mbz7s","version":"v1"}
```

And this shows precisely how the environments differ, at any time, without a cluster:

```bash
diff <(kubectl kustomize kustomize/overlays/test) <(kubectl kustomize kustomize/overlays/production)
```

### The name with a strange ending

Look at the ConfigMap that was created:

```text
configmap/booking-settings-h22bb2c9fg created
```

Kustomize added a **hash**, a short fingerprint of the content, and wrote the same name into the
Deployment. It looks untidy. It solves a problem that catches almost everybody.

The booking app reads its greeting from an environment variable, which is fixed when the container
starts (lesson 06). To see what happens without the hash, we switched it off with
`disableNameSuffixHash: true` and changed the greeting from "three" to "four":

```text
configmap/booking-settings configured
service/booking unchanged
deployment.apps/booking unchanged
{"app":"booking","greeting":"three","pod":"booking-f94d95bc-hfwtj","version":"v2"}
```

The ConfigMap in the cluster said "four". The app said "three", and would have gone on saying it until
some Pod happened to be replaced, perhaps weeks later, and then only that Pod. The apply was a success,
and nothing had changed.

With the hash, new content means a new name. A new name changes the Pod template. A changed Pod template
starts a rolling update. So a change of settings is rolled out as carefully as a new version:

```text
configmap/booking-settings-d7b6hgmtb8 created
deployment.apps/booking configured
```

`kubectl rollout undo` works for settings too, because the previous ConfigMap still exists under its old
name. The other side of the coin is that old ConfigMaps pile up. `kubectl apply` never deletes what is
no longer in the files. In lesson 20 a GitOps tool does that for you.

## Helm: fill in the blanks, and remember

A [Helm chart](manifests/chart/) is a folder with a fixed layout:

```text
chart/
  Chart.yaml            name, chart version, app version
  values.yaml           every setting with its default
  values.schema.json    which settings are allowed, and of which type (optional, worth it)
  templates/            YAML with placeholders
```

In a template, everything between double braces is replaced:

```yaml
spec:
  replicas: {{ .Values.replicas }}
  ...
          image: "{{ .Values.image.repository }}:{{ .Values.image.tag | default .Chart.AppVersion }}"
```

`.Values` comes from `values.yaml` and from whatever you pass at installation. `.Release` describes the
installation and `.Chart` the chart. The `|` passes a value on to a function, so the image tag above
falls back to the app version of the chart.

[values-production.yaml](manifests/values-production.yaml) plays the part of an overlay:

```yaml
replicas: 3
greeting: Welcome aboard the Harbour Line
```

```bash
kubectl create namespace lesson-19-helm
kubectl config set-context --current --namespace lesson-19-helm
helm install booking chart --wait
```

```text
NAME: booking
NAMESPACE: lesson-19-helm
STATUS: deployed
REVISION: 1
DESCRIPTION: Install complete
```

`booking` is the name of the **release**. Because the templates use the release name in every object
name, you can install the same chart again as `harbour` next to it. Kustomize can do this too, with
`namePrefix`.

### Upgrade, history, rollback

```bash
helm upgrade booking chart -f values-production.yaml --wait
helm rollback booking 1
helm history booking
```

```text
REVISION   STATUS       CHART           APP VERSION   DESCRIPTION
1          superseded   booking-0.1.0   v1            Install complete
2          superseded   booking-0.1.0   v1            Upgrade complete
3          deployed     booking-0.1.0   v1            Rollback to 1
```

A Helm rollback goes back with the whole release: Deployment, Service and settings together.
`kubectl rollout undo` only knows the Pod template.

The history is stored in the cluster, one Secret per revision, ten at most by default. We decoded one,
and it contains the values that were used:

```text
{"name":"booking","version":12,"config":{"greeting":"Welcome aboard the Harbour Line","replicas":3}}
```

A password given to Helm as a value is therefore stored there as well, in every revision. Let the chart
refer to an existing Secret by name instead.

Helm's templates have the same problem with settings that Kustomize solves with the hash. The usual
answer is an annotation on the Pod that contains a checksum of the ConfigMap. You will find it in
[deployment.yaml](manifests/chart/templates/deployment.yaml).

## What changed in Helm 4

This course uses Helm 4.3. Much of what you find on the internet was written for Helm 3, which receives
security fixes [until 10 February 2027](https://helm.sh/blog/helm-v3-end-of-life/) and nothing after
that. Charts continue to work. One caution about versions:
[Helm's table](https://helm.sh/docs/topics/version_skew/) lists 4.3 for Kubernetes 1.34 to 1.37.
Everything in this lesson worked for us on 1.38, but the project does not promise it, so in production
wait for a Helm release that lists your version.

These differences matter in daily work. We tried the first three; the last two come from the Helm
documentation:

| Topic | Helm 3 | Helm 4 |
|---|---|---|
| How objects are sent | Helm calculates the change itself | Server-side apply for new releases |
| Someone else changed a field | Overwritten without a word | The upgrade stops with a conflict |
| Going back automatically | `--atomic` | `--rollback-on-failure`; the old name still works, with a warning |
| Replacing objects by force | `--force` | `--force-replace` |
| Post-renderer | Any program | Must be a Helm plugin |

A release that was created by Helm 3 keeps the old method when Helm 4 upgrades it.

### The upgrade that Helm 4 refused

The second row deserves a closer look. Imagine a busy evening. A colleague adds two copies by hand, and
the next day the ordinary release runs:

```bash
kubectl scale deployment booking --replicas=5
helm upgrade booking chart -f values-production.yaml
```

```text
Error: UPGRADE FAILED: conflict occurred while applying object lesson-19-helm/booking apps/v1, Kind=Deployment:
Apply failed with 1 conflict: conflict with "kubectl" with subresource "scale" using apps/v1: .spec.replicas
```

We did the same with Helm 3.22.2. It printed `Happy Helming!` and set the count back from five to three.

Which is better? Helm 3 undid a colleague's decision and told nobody. Helm 4 asks. With **server-side
apply**, the API server remembers which tool set which field (you saw this as `managedFields` in lesson
18), and it refuses when a second tool wants to change a field that belongs to the first. The error
names the tool and the field, so you can decide:

- The change by hand was a mistake or is no longer needed: repeat with `--force-conflicts`. Helm takes
  the field back.
- The change is right: put it into the values file, so that both agree.
- An autoscaler should own the count: leave `replicas` out of the template altogether. Take care on the
  day you remove it. We deleted the line from the template of a running release, and the upgrade set the
  count from three to **one**, the default for a missing value. It is safe once another tool has changed
  the number, as an autoscaler does: after `kubectl scale` to four, the same upgrade kept four. Lesson
  13 explains the trap and the safe steps for `kubectl apply`.

Here the extra copies are no longer needed, so take the field back. Until you do, every further upgrade
fails in the same way:

```bash
helm upgrade booking chart -f values-production.yaml --force-conflicts
```

Expect this error in your pipelines after moving to Helm 4. It is not a fault in Helm. It shows a change
that used to disappear.

### "STATUS: deployed" is not "it works"

One thing has not changed. We upgraded to an image that does not exist:

```bash
helm upgrade booking chart -f values-production.yaml --set image.tag=v9
```

```text
STATUS: deployed
DESCRIPTION: Upgrade complete
```

That took one second, and the new Pod was in `ErrImagePull`. "Deployed" means that the API server
accepted the objects.

Helm can look at the result and go back by itself, with `--rollback-on-failure`. But go back to *what*?
To the last release that Helm recorded as deployed. At this moment that is the broken v9. We tried it
with another bad image on top, and Helm "rolled back" to v9, waited, and failed again:

```text
Error: UPGRADE FAILED: an error occurred while rolling back the release. original upgrade error: ...
```

This happens in real pipelines: one upgrade without a check is enough to spoil the way back for the next
one. So first restore a release that works, and let Helm prove it:

```bash
helm upgrade booking chart -f values-production.yaml --wait --timeout 60s
```

Now the safety net has something to fall back on:

```bash
helm upgrade booking chart -f values-production.yaml --set image.tag=v9 --rollback-on-failure --timeout 25s
```

```text
Error: UPGRADE FAILED: release booking failed, and has been rolled back due to rollback-on-failure being set:
resource Deployment/lesson-19-helm/booking not ready. status: InProgress, message: Updated: 1/3
```

Use this in **every** upgrade of a pipeline, from the first one, with a timeout that is longer than your
slowest start.

## Templating pitfalls

A template is text. Helm pastes values into it, and only then reads the result as YAML. Most trouble
comes from this.

**A version that is a number.** We wrote `tag: 1.10` in a values file and rendered it:

```text
image: "ferry/booking:1.1"
```

To YAML, 1.10 is a number, and numbers have no zero at the end. You would have installed version 1.1, or
received a puzzling "image not found". Write `tag: "1.10"`. In the same way, an unquoted `yes` in the
values became `"true"` in our ConfigMap.

**A setting that nobody reads.** `--set replica=5`, without the s, is no error for Helm. The chart uses
its default, and you believe that you have five copies.

Both mistakes are caught by a [schema](manifests/chart/values.schema.json), a file that lists the
allowed settings and their types:

```text
Error: values don't meet the specifications of the schema(s) in the following chart(s):
booking:
- at '/image/tag': got number, want string
```
```text
- at '': additional properties 'replica' not allowed
```

It takes ten minutes to write, and it is the best thing that you can do for the users of a chart.

**A missing `quote`.** A greeting such as `Mind the gap: deck 2` contains a colon. Without `| quote` in
the template, it breaks the YAML around it: `mapping values are not allowed in this context`. Quote
every text that comes from outside.

**Wrong indentation.** `toYaml` and `include` insert several lines, which must be moved to the right
place with `nindent`. When the number is wrong, the error mentions a line of the *result*, not of your
template. `helm template --debug` prints the result, so you can look at that line.

**`--set` that forgets.** This is about upgrades, and it surprised us most often:

```bash
helm upgrade booking chart --set greeting=Hello
helm upgrade booking chart --set replicas=3
helm get values booking
```

```text
USER-SUPPLIED VALUES:
replicas: 3
```

The greeting is gone. As soon as you pass any value, Helm starts again from the chart's defaults and
forgets what you gave last time. `--reset-then-reuse-values` keeps your earlier values on top of the new
defaults. Better: keep all settings in one values file in Git, and pass that file every time. Then there
is nothing to forget.

## Using somebody else's chart

One command installs a complete database or monitoring system. It also lets a stranger's templates
create objects with your permissions. Before you install one, take four steps. Here with metrics-server,
a small and trustworthy example:

```bash
helm repo add metrics-server https://kubernetes-sigs.github.io/metrics-server/

# 1. Pin: choose a version and always name it
helm search repo metrics-server/metrics-server --versions

# 2. Read: what will be created, and from which images?
helm template metrics-server metrics-server/metrics-server --version 3.14.0 -n kube-system > rendered.yaml
grep -E '^kind:|image:' rendered.yaml | sort | uniq -c

# 3. Check the permissions
grep -A 20 'kind: ClusterRole$' rendered.yaml

# 4. Compare with what is running
kubectl diff -f rendered.yaml
```

```text
      1           image: registry.k8s.io/metrics-server/metrics-server:v0.9.0
      1 kind: APIService
      2 kind: ClusterRole
      2 kind: ClusterRoleBinding
      1 kind: Deployment
      1 kind: RoleBinding
      1 kind: Service
      1 kind: ServiceAccount
```

Seven kinds of object, one image from the registry of the Kubernetes project, and two ClusterRoles,
which are worth reading (lesson 14). Without `--version` you get whatever is newest today, and something
else tomorrow. For charts in an OCI registry, Helm 4 can go one step further and install by digest
(`oci://.../chart@sha256:...`), so that nobody can replace the content behind a version.

For step 4 before an **upgrade**, render the new version with your own values and pipe it to
`kubectl diff -f -`. This is the most useful minute of the whole upgrade. Two more points: keep your
changes in a values file and never edit the chart itself, and read the chart's notes about **CRDs**
(lesson 22), because Helm installs the ones in a chart's `crds/` folder once and does not upgrade them.

Clean up the example:

```bash
rm rendered.yaml
helm repo remove metrics-server
```

## Which one, when?

| Situation | Choose | Because |
|---|---|---|
| Your own app in a few environments | Kustomize | Plain YAML, short differences, nothing to install |
| You give the app to other teams or customers | Helm | Versions, documented settings, one command |
| You install third-party software | Helm | That is how most of it is delivered |
| A chart lacks one setting that you need | Both | Render with Helm, patch the result with Kustomize |
| One app, one environment | Neither | A few YAML files are easier than any tool |

A good rule for the beginning: Kustomize for what you own, Helm for what you download.

## Design guidance

- **Keep the base complete.** It should be possible to apply it on its own.
- **Keep differences short.** If an overlay is longer than the base, it is a copy again.
- **Few settings.** Every value in a chart is a promise that you must keep and test. Add one when
  somebody needs it.
- **Never change the selector labels** of a chart after the first installation. The field is immutable
  (lesson 04), and the upgrade will fail.
- **Test the rendered result.** Both tools report far fewer mistakes than you would expect. In a
  pipeline, render every environment and check it with `kubectl apply --dry-run=server`.
- **Do not template everything.** A chart with a condition around every line is a program without tests.

## Common mistakes

| What you see | Likely cause | Fix |
|---|---|---|
| The setting changed, the app did not | ConfigMap without a hash or checksum | Use the generator's hash, or a checksum annotation |
| Kustomize ignores the new image tag | `images: name` does not match the image name exactly | Use the full name as written in the base |
| `conflict with "kubectl"` | Somebody changed the field by hand | Decide who owns it, then `--force-conflicts` or change the values |
| `STATUS: deployed`, Pods broken | Helm did not wait | `--rollback-on-failure --timeout` |
| Settings disappear after an upgrade | `--set` replaced the earlier values | One values file, passed every time |
| Image tag `1.1` instead of `1.10` | YAML read a number | Quotes, and a schema |

## Break it, then fix it

A colleague prepared an overlay for the winter season. It should run `v2` with the greeting "Winter
timetable":

```bash
kubectl apply -n lesson-19-test -k kustomize/overlays/broken
kubectl rollout status -n lesson-19-test deployment/booking
visit lesson-19-test booking
```

Everything is applied, everything is green, and the answer is `v1` with "Welcome aboard". There are
**two** mistakes in [kustomization.yaml](manifests/kustomize/overlays/broken/kustomization.yaml). Find
them without applying anything again.

<details>
<summary>Hint</summary>

Render the overlay with `kubectl kustomize` and look at every line with `image:`, `GREETING` or
`booking-setting`. Which ConfigMap does the Deployment use?

</details>

<details>
<summary>Solution</summary>

```text
  GREETING: Winter timetable
  name: booking-setting-tdc5mdk756
  GREETING: Welcome aboard
  name: booking-settings-88dtkf8kth
            name: booking-settings-88dtkf8kth
        image: ferry/booking:v1
```

1. The image rule names `booking`, but the image in the base is called `ferry/booking`. A rule that
   matches nothing is ignored.
2. The generator says `booking-setting`, without the s. So Kustomize created a second ConfigMap that
   nobody uses, next to the original.

Correct both names, and add `behavior: merge` to the generator, because it now changes an existing
ConfigMap:

```yaml
images:
  - name: ferry/booking
    newTag: v2
configMapGenerator:
  - name: booking-settings
    behavior: merge
    literals:
      - GREETING=Winter timetable
```

Neither tool knows what you meant. Only the rendered result shows what you will get.

</details>

## The story so far

The booking service is now described once, and each environment has a short file that says what is
special about it. Yet somebody still has to run the command, from a laptop, with powerful permissions,
and hope that nobody has changed the cluster since. Lesson 20 removes that person.

## Trade-offs

| Choice | You gain | You pay |
|---|---|---|
| Kustomize | Readable files, no extra tool | No release history, no packages, no conditions |
| Helm | Packages, versions, rollback of everything | Templates that are harder to read and to test |
| Plain copies | No tool to learn | Differences that nobody can explain |
| Many chart settings | Fits many users | Combinations that nobody has tested |
| A strict schema | Mistakes are found before the installation | One more file to maintain |

## Check yourself

**1. You change a greeting in a ConfigMap and apply it. The apply succeeds, but visitors see the old
text. Why, and how do both tools solve it?**

<details>
<summary>Answer</summary>

Environment variables are read when the container starts, and nothing told the Deployment to replace its
Pods. Kustomize puts a hash into the ConfigMap's name, and charts put a checksum into a Pod annotation.
Both change the Pod template, which starts a rolling update.

</details>

**2. After moving to Helm 4, an upgrade fails with `conflict with "kubectl"`. What has happened, and
what did Helm 3 do in this case?**

<details>
<summary>Answer</summary>

Somebody changed a field by hand that the chart also sets. Helm 4 uses server-side apply, and the API
server refuses to let one tool silently overwrite another. Helm 3 simply overwrote the change. Decide
which value is right, then use `--force-conflicts` or update the values file.

</details>

**3. `helm upgrade` prints `STATUS: deployed`. Which question has it not answered?**

<details>
<summary>Answer</summary>

Whether the Pods run. It only says that the API server accepted the objects. Use `--wait` or
`--rollback-on-failure` with a timeout.

</details>

**4. You upgraded with `--set greeting=Hello` last week, and today with `--set replicas=3`. What is the
greeting now?**

<details>
<summary>Answer</summary>

The default from the chart. Passing any value makes Helm start from the defaults again. Keep all values
in one file.

</details>

**5. Name three things to do before you install a chart from the internet.**

<details>
<summary>Answer</summary>

Pin the version, render it and read what it creates and from which images, and check the permissions
that it asks for. For an upgrade, add `kubectl diff`.

</details>

## Key points

- A copy does not say why it is different. An overlay or a values file does.
- Kustomize patches real YAML. Helm fills in templates and keeps a history.
- Settings must change the Pod template, or nothing is rolled out.
- Both tools ignore names that match nothing. Always look at the rendered result.
- Helm 4 stops at a conflict where Helm 3 overwrote it.
- Pin, read and compare third-party charts before you install them.

## Clean up

```bash
cd ../../..
helm uninstall booking -n lesson-19-helm
kubectl config set-context --current --namespace default
kubectl delete namespace lesson-19-test lesson-19-production lesson-19-helm
```

To check everything in this lesson automatically: `bash lessons/19-helm-kustomize/verify.sh`

## Read more

- [Managing objects with Kustomize](https://kubernetes.io/docs/tasks/manage-kubernetes-objects/kustomization/)
- [Server-side apply](https://kubernetes.io/docs/reference/using-api/server-side-apply/)
- [Helm 4 overview](https://helm.sh/docs/overview/)
- [Helm: chart best practices](https://helm.sh/docs/chart_best_practices/)
- [Helm: schema files](https://helm.sh/docs/topics/charts/#schema-files)
